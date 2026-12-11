import Foundation
@testable import PRHubCore
import PRHubTestSupport
import PRKitTestSupport
import Testing

private let worker = URL(string: "https://prhub.example.workers.dev")!

/// The build's flags: a Debug launch's overrides win.
struct HostedBuildFlagTests {
    @Test func debugOverridesTakePrecedenceOverBuildFlags() {
        let overrides = InMemoryKeyValueStore()
        overrides.set("YES", forKey: "PRHubSelfHosted")
        #expect(PRHubBuild(info: ["PRHubSelfHosted": "NO"], overrides: overrides).selfHosted)
    }
}

/// `WorkerConnection` on the hosted Worker: sign-in to the first config, signed out, a forgotten session, Sign out,
/// Delete Account, the key, and setup links in a build without self-hosting.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct HostedConnectionTests {
    private let resources = UnitResources()
    private static let build = PRHubBuild(hostedURL: worker, signInWithGitHub: true, selfHosted: false, samples: true)

    final class Fake: Sendable {
        let config = Shared(DeviceConfig(
            features: [.push], login: "octocat", hosted: true,
            account: .init(state: .signedIn, login: "octocat", userId: "4242")
        ))
        let configError = Shared<AccountClient.Failure?>(nil)
        let secret = Shared<String?>(nil)
        let calls = Shared<[String]>([])
        /// Each `GET /device/config`: whether it asked for `fresh=1`.
        let configReads = Shared<[Bool]>([])
        /// While true, a config read waits before it answers.
        let holdsConfig = Shared(false)
        let configStarted = AsyncStream<Void>.makeStream()
        let configRelease = AsyncStream<Void>.makeStream()
        let signInResult = Shared(SignInResult(secret: "4242.new", login: "octocat", userId: "4242"))
        let signInError = Shared<SignInError?>(nil)
        let actionError = Shared<AccountClient.Failure?>(nil)
        let keySet = Shared(AccountClient.KeySet(anthropicKey: true, askAI: true, askProblem: nil))

        func record(_ call: String) {
            calls.with { $0.append(call) }
        }

        /// An account action: recorded, then refused with `actionError` when one is set.
        func act(_ call: String) throws {
            record(call)
            if let error = actionError.with({ $0 }) {
                throw error
            }
        }
    }

    private func makeConnection(
        _ fake: Fake, paired: Bool = false, usage: UsageAnalytics? = nil
    ) throws -> WorkerConnection {
        let endpoint = try resources.endpoint()
        if paired {
            try endpoint.save(worker)
            fake.secret.with { $0 = "4242.old" }
        }
        let hosted = WorkerConnection.Hosted(
            worker: worker,
            signIn: {
                fake.record("signIn")
                if let error = fake.signInError.with({ $0 }) {
                    throw error
                }
                return fake.signInResult.with { $0 }
            },
            saveSecret: { secret in fake.secret.with { $0 = secret } },
            signOut: { fake.record("signOut \(fake.secret.with { $0 } ?? "-")") },
            deleteAccount: { try fake.act("delete") },
            setAnthropicKey: { key in
                try fake.act("setKey \(key)")
                fake.config.with { $0.account?.anthropicKey = true }
                return fake.keySet.with { $0 }
            },
            removeAnthropicKey: {
                fake.record("removeKey")
                fake.config.with { $0.account?.anthropicKey = false }
            },
            setLinearKey: { _ in try fake.act("setLinearKey") },
            removeLinearKey: { fake.record("removeLinearKey") }
        )
        return WorkerConnection(
            endpoint: endpoint,
            pairing: DevicePairing(pair: { _, _ in
                Issue.record("no pairing in this build")
                throw PairingClient.Failure.transport
            }, save: { _ in }),
            fetchConfig: { fresh in
                fake.configReads.with { $0.append(fresh) }
                if fake.holdsConfig.with({ $0 }) {
                    fake.configStarted.continuation.yield(())
                    for await _ in fake.configRelease.stream {
                        break
                    }
                }
                if let error = fake.configError.with({ $0 }) {
                    throw error
                }
                return fake.config.with { $0 }
            },
            forgetSecret: { fake.secret.with { $0 = nil } },
            defaults: resources.defaults(),
            build: Self.build, usage: usage ?? resources.usage(), hosted: hosted
        )
    }

    @Test func aSignInKeepsTheSessionAndReadsTheConfigBeforeTheListShows() async throws {
        let fake = Fake()
        let connection = try makeConnection(fake)
        #expect(connection.showsOnboarding && !connection.isHosted)
        let outcome = await connection.signIn()
        #expect(outcome == .samePerson)
        #expect(fake.secret.with { $0 } == "4242.new")
        #expect(connection.host == "prhub.example.workers.dev")
        #expect(connection.isHosted && !connection.showsOnboarding && !connection.needsSignInAgain)
        #expect(connection.config?.account?.login == "octocat")
        #expect(fake.configReads.with { $0 } == [true], "sign-in asks for fresh installations at once")
        #expect(connection.phase == .idle)
    }

    @Test func refreshInstallationsReadsConfigFreshWhileShowingChecking() async throws {
        let fake = Fake()
        let connection = try makeConnection(fake, paired: true)
        fake.holdsConfig.with { $0 = true }
        let reading = Task { await connection.refreshInstallations() }
        defer {
            reading.cancel()
            fake.configStarted.continuation.finish()
            fake.configRelease.continuation.finish()
        }
        for await _ in fake.configStarted.stream {
            break
        }
        #expect(connection.isCheckingInstallations, "Checking GitHub while Settings re-scans installations")
        fake.holdsConfig.with { $0 = false }
        fake.configRelease.continuation.yield(())
        await reading.value
        #expect(fake.configReads.with { $0 } == [true])
        #expect(!connection.isCheckingInstallations)
    }

    @Test func backFromGitHubsInstallPagesTheConfigIsReadFreshOnceWhileItSaysChecking() async throws {
        let fake = Fake()
        let connection = try makeConnection(fake, paired: true)
        await connection.refreshConfig()
        try connection.leavesForGitHub(#require(URL(string: "https://github.com/acme/api/pull/7")))
        await connection.refreshConfig()
        #expect(fake.configReads.with { $0 } == [false, false], "a PR link is not GitHub's install pages")

        connection.leavesForGitHub(PRHubBuild.appInstallURL)
        fake.holdsConfig.with { $0 = true }
        let reading = Task { await connection.refreshConfig() }
        defer {
            reading.cancel()
            fake.configStarted.continuation.finish()
            fake.configRelease.continuation.finish()
        }
        for await _ in fake.configStarted.stream {
            break
        }
        #expect(connection.isCheckingInstallations, "Checking GitHub while the Worker reads")
        fake.holdsConfig.with { $0 = false }
        fake.configRelease.continuation.yield(())
        await reading.value
        #expect(fake.configReads.with { $0 } == [false, false, true])
        #expect(!connection.isCheckingInstallations)
        await connection.refreshConfig()
        #expect(fake.configReads.with { $0 }.last == false, "only the first foreground after GitHub")
    }

    @Test func aFailedOrCancelledSignInKeepsNothing() async throws {
        let fake = Fake()
        let connection = try makeConnection(fake)
        fake.signInError.with { $0 = .denied }
        #expect(await connection.signIn() == nil)
        #expect(connection.phase == .signInFailed(.denied))
        fake.signInError.with { $0 = .cancelled }
        #expect(await connection.signIn() == nil)
        #expect(connection.phase == .idle)
        #expect(fake.secret.with { $0 } == nil && connection.showsOnboarding)
    }

    @Test func aSignInIsRecordedFromStartToEnd() async throws {
        let fake = Fake()
        let sink = AnalyticsTests.RecordingAnalytics()
        let connection = try makeConnection(fake, usage: resources.usage(sink))
        fake.signInError.with { $0 = .server(status: 502) }
        _ = await connection.signIn()
        fake.signInError.with { $0 = nil }
        _ = await connection.signIn()
        #expect(sink.events == [
            .onboardingPathChosen(.signInWithGitHub), .signInStarted(.onboarding), .signInFailed(.serverError),
            .onboardingPathChosen(.signInWithGitHub), .signInStarted(.onboarding), .signInSucceeded,
        ])
    }

    @Test func signInAgainIsNotAnOnboardingPath() async throws {
        let sink = AnalyticsTests.RecordingAnalytics()
        let connection = try makeConnection(Fake(), paired: true, usage: resources.usage(sink))
        _ = await connection.signIn()
        #expect(sink.events == [.signInStarted(.signInAgain), .signInSucceeded])
    }

    @Test func theKeyAndTheAccountAreRecordedOnceTheWorkerHasThem() async throws {
        let fake = Fake()
        let sink = AnalyticsTests.RecordingAnalytics()
        let connection = try makeConnection(fake, paired: true, usage: resources.usage(sink))
        try await connection.setAnthropicKey("key-0123456789abcdefghij")
        try await connection.removeAnthropicKey()
        fake.actionError.with { $0 = .server("anthropic_key_invalid", 422) }
        await #expect(throws: AccountActionError.keyRefused) {
            try await connection.setAnthropicKey("bad-key-012345678901")
        }
        fake.actionError.with { $0 = nil }
        try await connection.deleteAccount()
        #expect(sink.events == [
            .anthropicKeySet, .anthropicKeyRemoved, .accountActionFailed(.anthropicKeySet, .keyRefused),
            .accountDeleted,
        ])
    }

    @Test func linearsConnectionAndEachRefusalAreRecorded() async throws {
        let fake = Fake()
        let sink = AnalyticsTests.RecordingAnalytics()
        let connection = try makeConnection(fake, paired: true, usage: resources.usage(sink))
        fake.actionError.with { $0 = .server("linear_key_invalid", 422) }
        await #expect(throws: AccountActionError.linearKeyRefused) { try await connection.setLinearKey("lin_api_bad") }
        fake.actionError.with { $0 = .transport }
        await #expect(throws: AccountActionError.unreachable) { try await connection.setLinearKey("lin_api_bad") }
        await #expect(throws: AccountActionError.unreachable) { try await connection.deleteAccount() }
        fake.actionError.with { $0 = nil }
        try await connection.setLinearKey("lin_api_0123456789")
        try await connection.removeLinearKey()
        #expect(sink.events == [
            .accountActionFailed(.linearKeySet, .linearKeyRefused), .accountActionFailed(.linearKeySet, .unreachable),
            .accountActionFailed(.deleteAccount, .unreachable), .linearConnected, .linearDisconnected,
        ])
    }

    @Test func signedOutByGitHubShowsSignInAgainAndSigningInEndsTheOldSession() async throws {
        let fake = Fake()
        fake.config.with { $0.account = .init(state: .signedOut, login: "octocat", userId: "4242", reason: "revoked") }
        let connection = try makeConnection(fake, paired: true)
        await connection.refreshConfig()
        #expect(connection.needsSignInAgain)
        fake.config.with { $0.account = .init(state: .signedIn, login: "octocat", userId: "4242") }
        #expect(await connection.signIn() == .samePerson)
        #expect(!connection.needsSignInAgain)
        #expect(fake.calls.with { $0 } == ["signIn", "signOut 4242.old"])
        #expect(fake.secret.with { $0 } == "4242.new")
    }

    @Test func anotherAccountIsANewPerson() async throws {
        let fake = Fake()
        let connection = try makeConnection(fake, paired: true)
        await connection.refreshConfig()
        fake.signInResult.with { $0 = SignInResult(secret: "77.new", login: "hubot", userId: "77") }
        #expect(await connection.signIn() == .newPerson)
    }

    @Test func theSignedOutPushShowsSignInAgainAtOnce() async throws {
        let fake = Fake()
        let connection = try makeConnection(fake, paired: true)
        await connection.refreshConfig()
        // The Worker cannot be asked: the push alone decides.
        fake.configError.with { $0 = .transport }
        await connection.signedOutByGitHub()
        #expect(connection.needsSignInAgain)
    }

    @Test func a401SignedOutShowsSignInAgain() async throws {
        let fake = Fake()
        let sink = AnalyticsTests.RecordingAnalytics()
        let connection = try makeConnection(fake, paired: true, usage: resources.usage(sink))
        await connection.refreshConfig()
        fake.configError.with { $0 = .server("signed_out", 401) }
        await connection.checkSession()
        #expect(connection.needsSignInAgain && connection.isPaired)
        #expect(sink.events == [.sessionEnded(.githubSignedOut)])
    }

    @Test func aSessionTheWorkerForgotIsForgottenHere() async throws {
        let fake = Fake()
        let sink = AnalyticsTests.RecordingAnalytics()
        let connection = try makeConnection(fake, paired: true, usage: resources.usage(sink))
        await connection.refreshConfig()
        fake.configError.with { $0 = .server("unauthorized", 401) }
        await connection.checkSession()
        #expect(connection.showsOnboarding && fake.secret.with { $0 } == nil)
        #expect(connection.phase == .signInFailed(.sessionEnded))
        #expect(sink.events == [.sessionEnded(.workerForgot)])
    }

    @Test func signOutEndsTheSessionAndForgetsIt() async throws {
        let fake = Fake()
        let connection = try makeConnection(fake, paired: true)
        await connection.refreshConfig()
        await connection.signOut()
        #expect(fake.calls.with { $0 } == ["signOut 4242.old"])
        #expect(connection.showsOnboarding && connection.config == nil && fake.secret.with { $0 } == nil)
    }

    @Test func deleteAccountForgetsEverythingOnceTheWorkerHasDeleted() async throws {
        let fake = Fake()
        let connection = try makeConnection(fake, paired: true)
        await connection.refreshConfig()
        fake.actionError.with { $0 = .transport }
        await #expect(throws: AccountActionError.unreachable) { try await connection.deleteAccount() }
        #expect(connection.isPaired, "a failed delete keeps the account")
        // Already gone on the Worker: nothing left to delete there.
        fake.actionError.with { $0 = .server("unauthorized", 401) }
        try await connection.deleteAccount()
        #expect(connection.showsOnboarding && fake.secret.with { $0 } == nil)
    }

    @Test func theKeyIsSetAndRemovedAndTheConfigSaysSo() async throws {
        let fake = Fake()
        let connection = try makeConnection(fake, paired: true)
        await connection.refreshConfig()
        try await connection.setAnthropicKey("key-0123456789abcdefghij")
        #expect(connection.config?.account?.anthropicKey == true)
        try await connection.removeAnthropicKey()
        #expect(connection.config?.account?.anthropicKey == false)
        fake.actionError.with { $0 = .server("anthropic_key_invalid", 422) }
        await #expect(throws: AccountActionError.keyRefused) { try await connection.setAnthropicKey("bad-key-012345678901") }
    }

    @Test func aSavedKeyCanReturnAnAskSetupMessage() async throws {
        let fake = Fake()
        fake.keySet.with {
            $0 = .init(anthropicKey: true, askAI: false, askProblem: "Anthropic denied Claude Managed Agents access for this key.")
        }
        let connection = try makeConnection(fake, paired: true)
        await connection.refreshConfig()
        let message = try await connection.setAnthropicKey("key-0123456789abcdefghij")
        #expect(message == "Ask isn't available for this key: Anthropic denied Claude Managed Agents access for this key.")
        #expect(connection.config?.account?.anthropicKey == true)
    }

    @Test func aSetupLinkInABuildWithoutSelfHostingSaysSo() async throws {
        let connection = try makeConnection(Fake())
        try connection.open(#require(URL(string: "prhub://setup?worker=https%3A%2F%2Fpr-review.alex.workers.dev&code=7KQ2M9XA")))
        #expect(connection.phase == .selfHostedOff)
        await connection.connect(text: "prhub://setup?worker=https%3A%2F%2Fpr-review.alex.workers.dev&code=7KQ2M9XA")
        #expect(connection.phase == .selfHostedOff && connection.showsOnboarding)
    }

    @Test func aPairedSelfHostedWorkerKeepsWorkingWithoutTheFlag() async throws {
        let endpoint = try resources.endpoint(saving: "https://pr-review.alex.workers.dev")
        let connection = WorkerConnection(
            endpoint: endpoint,
            pairing: DevicePairing(pair: { _, _ in throw PairingClient.Failure.transport }, save: { _ in }),
            fetchConfig: { _ in DeviceConfig(features: [.push], login: "alex") }, forgetSecret: {},
            defaults: resources.defaults(), build: Self.build, usage: resources.usage()
        )
        await connection.refreshConfig()
        #expect(connection.isPaired && !connection.showsOnboarding)
        #expect(!connection.isHosted && !connection.needsSignInAgain)
        #expect(connection.config?.login == "alex")
        try endpoint.clear()
    }
}
