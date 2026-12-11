import DurableNetworking
import Foundation
@testable import PRHubCore
@testable import PRKit
import PRKitTestSupport
import Testing

@MainActor
struct PRHubScreenTests {
    private let resources = UnitResources()
    private static let checkout = PullRequestRef(repo: "acme/web", number: 412)

    @Test func theExplicitMissingKeyFlagPointsTheHostedReviewCardAtAISettings() {
        let selfHosted = PRHubPRHost.configuration(DeviceConfig(features: [.push]))
        #expect(!selfHosted.isOn(.keyLines) && selfHosted.keyLinesHint == nil && selfHosted.aiSettingsURL == nil)
        let hosted = PRHubPRHost.configuration(DeviceConfig(features: [.push], hosted: true, aiKeyRequired: true))
        #expect(!hosted.isOn(.keyLines) && hosted.keyLinesHint == PRHubPRHost.anthropicKeyHint)
        #expect(hosted.aiSettingsURL == PRHubBuild.aiSettingsURL)
    }

    @Test func aSettingsLinkCanOpenTheAISection() {
        let navigation = resources.environment().navigation
        navigation.settingsPath.append("nested")
        #expect(navigation.openSettingsLink(PRHubBuild.settingsURL))
        #expect(navigation.selectedTab == .settings && navigation.settingsSection == nil)
        #expect(navigation.settingsPath.count == 1)

        #expect(PRHubBuild.aiSettingsURL.path() == "/ai")
        #expect(navigation.openSettingsLink(PRHubBuild.aiSettingsURL))
        #expect(navigation.selectedTab == .settings && navigation.settingsSection == .ai)
        #expect(navigation.settingsPath.isEmpty)
    }

    @Test func connectingLinearOpensLinearInSettings() {
        let environment = resources.environment()
        environment.navigation.showLinearSettings()
        #expect(environment.navigation.selectedTab == .settings && environment.navigation.settingsSection == .linear)
    }

    @Test func aRefusedSignInFromTheSamplesKeepsThemAndSaysWhy() async throws {
        let worker = try #require(URL(string: "https://prhub.example.workers.dev"))
        let settings = resources.defaults()
        let connection = try WorkerConnection(
            endpoint: resources.endpoint(),
            pairing: DevicePairing(pair: { _, _ in throw PairingClient.Failure.transport }, save: { _ in }),
            fetchConfig: { _ in DeviceConfig(features: []) }, forgetSecret: {}, defaults: settings,
            build: PRHubBuild(hostedURL: worker, signInWithGitHub: true, selfHosted: false, samples: true),
            usage: resources.usage(),
            hosted: WorkerConnection.Hosted(
                worker: worker, signIn: { throw SignInError.denied }, saveSecret: { _ in }, signOut: {},
                deleteAccount: {}, setAnthropicKey: { _ in .init(anthropicKey: true, askAI: true, askProblem: nil) },
                removeAnthropicKey: {}
            )
        )
        let environment = PRHubEnvironment(
            connection: connection, storage: resources.storage(settings: settings),
            alertPermission: resources.alertPermission(defaults: settings), usage: resources.usage(),
            network: PRNetwork(isOnline: true)
        )
        environment.startSample()
        let sample = try #require(environment.sample)
        _ = try await sample.prs.model.write(.comment(body: "Before signing in"), to: Self.checkout)

        await environment.leaveSample()
        #expect(environment.sample === sample, "still in the samples")
        #expect(connection.signInProblem != nil, "GitHub's refusal is said under the button")
        let row = try #require(sample.prs.model.rows.first { $0.number == Self.checkout.number })
        #expect(sample.prs.model.session(for: row).content?.detail.comments.nodes.last?.body == "Before signing in")
    }
}
