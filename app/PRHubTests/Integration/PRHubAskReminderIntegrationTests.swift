import DurableNetworking
import Foundation
@testable import PRHubCore
@testable import PRKit
import PRKitCore
import Testing
import UserNotifications

/// The host, PR model and a fixture Worker's reads and writes together drive the device's reminder lifecycle.
@MainActor
struct PRHubAskReminderIntegrationTests {
    private let resources = IntegrationResources()
    private static let first = PullRequestRef(repo: "acme/app", number: 7)
    private static let start = Date(timeIntervalSince1970: 1_700_000_000)

    @MainActor
    private final class Notifications {
        var requests: [String: PRHubAskReminders.Request] = [:]
        var pendingReads = 0
        var removals = 0
        let removed = AsyncStream<String>.makeStream()

        var center: PRHubAskReminders.Center {
            PRHubAskReminders.Center(
                add: { self.requests[$0.identifier] = $0 },
                pending: {
                    self.pendingReads += 1
                    return Array(self.requests.values)
                },
                remove: {
                    self.removals += 1
                    self.requests[$0] = nil
                    self.removed.continuation.yield($0)
                },
                clear: { self.requests.removeAll() }
            )
        }

        func request(for ref: PullRequestRef) -> PRHubAskReminders.Request? {
            requests[PRHubAskReminders.Request.identifier(for: ref)]
        }
    }

    private func nextEvent<Element: Sendable>(_ stream: AsyncStream<Element>) async -> Element? {
        await withTaskGroup(of: Element?.self) { group in
            group.addTask {
                var iterator = stream.makeAsyncIterator()
                return await iterator.next()
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(5))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private struct ReviewWorker: HTTPTransport {
        let activityAt: String?

        private struct List: Encodable {
            let prs: [PullRequestRow]
            let syncedAt = 0

            enum CodingKeys: String, CodingKey {
                case prs
                case syncedAt = "synced_at"
            }
        }

        private var row: PullRequestRow {
            PullRequestRow(
                repo: "acme/app", number: 7,
                title: "Fixture", head: "head", revision: "revision", diff: .tooLarge, detail: "detail",
                status: .init(
                    list: "review", author: "other", checks: "passing", review: "required", merge: "clean",
                    jaiReview: activityAt == nil ? nil : "approved", jaiReviewedAt: activityAt
                )
            )
        }

        private var detail: Data {
            let review = activityAt.map {
                """
                {"id":"review","author":{"login":"octocat"},"state":"APPROVED","body":"","submittedAt":"\($0)"}
                """
            } ?? ""
            return Data("""
            {"id":"PR_1","url":"https://github.com/acme/app/pull/7","head":"head","base":"main","headBranch":"feature",
            "author":null,"isAuthor":false,"body":"","additions":0,"deletions":0,"changedFiles":0,
            "reviewDecision":null,"mergeState":"CLEAN","labels":[],"checks":[],
            "comments":{"nodes":[]},"reviews":{"nodes":[\(review)]},"reviewThreads":{"nodes":[]},"title":null}
            """.utf8)
        }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            guard let url = request.url else {
                throw URLError(.badURL)
            }
            let data: Data = switch url.path {
            case "/prs": try JSONEncoder().encode(List(prs: [row]))
            case let path where path.hasSuffix("/ask"): Data(#"{"messages":[],"isWorking":true}"#.utf8)
            case let path where path.hasSuffix("/detail") || path.hasSuffix("/write"): detail
            case let path where path.hasSuffix("/diff"): Data()
            case "/device/event": Data()
            default: throw URLError(.unsupportedURL)
            }
            return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    private func environment(_ notifications: Notifications, activityAt: String? = nil) -> PRHubEnvironment {
        let settings = resources.defaults()
        let worker = URL(string: "https://fixture.invalid")!
        return PRHubEnvironment.offline(
            config: DeviceConfig(features: [.askAI], login: "octocat"),
            access: PRViewerAccess(baseURL: { worker }, bearer: { "fixture" }, discard: {}),
            worker: worker, isSample: false, usage: resources.usage(), transport: ReviewWorker(activityAt: activityAt),
            storage: PRHubStorage.onDisk(directory: resources.directory(), defaults: settings, sampleConfiguration: resources.defaults()),
            build: PRHubBuild(hostedURL: nil, signInWithGitHub: false, selfHosted: false, samples: true),
            alertPermission: PRHubAlertPermission(center: .init(status: { .authorized }, request: { true }), defaults: settings),
            network: PRNetwork(isOnline: true), reminderCenter: notifications.center
        )
    }

    @Test func hostWiresAskReviewAndSignOutToTheScheduler() async throws {
        let center = Notifications()
        let environment = environment(center)
        let question = PRAskQuestion(question: "Is it tested?", head: "head", anchor: nil)
        _ = try await environment.prs.model.ask(question, about: Self.first)
        await environment.askReminders.waitForIdle()
        #expect(center.request(for: Self.first) != nil)

        _ = try await environment.prs.model.write(.review(.approve, body: "", commit: "head", comments: []), to: Self.first)
        await environment.askReminders.waitForIdle()
        #expect(center.request(for: Self.first) == nil)

        _ = try await environment.prs.model.ask(question, about: Self.first)
        await environment.askReminders.waitForIdle()
        #expect(center.request(for: Self.first) != nil)
        await environment.signOut()
        #expect(center.requests.isEmpty)
    }

    @Test func realListAndDetailRefreshesCancelRemindersThroughTheHost() async throws {
        let center = Notifications()
        let now = Self.start
        let environment = environment(center, activityAt: now.addingTimeInterval(60).ISO8601Format())
        environment.prs.model.reviewControl.wallNow = { now }
        let question = PRAskQuestion(question: "Is it tested?", head: "head", anchor: nil)
        _ = try await environment.prs.model.ask(question, about: Self.first)
        await environment.askReminders.waitForIdle()
        #expect(center.request(for: Self.first) != nil)
        _ = await environment.prs.refresh(.foreground)
        await environment.askReminders.waitForIdle()
        #expect(center.request(for: Self.first) == nil)
        let identifier = PRHubAskReminders.Request.identifier(for: Self.first)
        #expect(await nextEvent(center.removed.stream) == identifier)

        _ = try await environment.prs.model.ask(question, about: Self.first)
        await environment.askReminders.waitForIdle()
        #expect(center.request(for: Self.first) != nil)
        _ = try await environment.prs.model.fetch(Self.first, row: nil)
        #expect(await nextEvent(center.removed.stream) == identifier)
        await environment.askReminders.waitForIdle()
        #expect(center.request(for: Self.first) == nil)
    }

    @Test func openingAPRDoesNotWaitForReminderObservation() async throws {
        let center = Notifications()
        let request = PRHubAskReminders.Request(ref: Self.first, askedAt: Self.start, seconds: 3600)
        center.requests[request.identifier] = request
        let activity = Self.start.addingTimeInterval(60)
        let environment = environment(center, activityAt: activity.ISO8601Format())
        let scanStarted = AsyncStream<Bool>.makeStream()
        let releaseScan = AsyncStream<Bool>.makeStream()
        let openReturned = AsyncStream<Bool>.makeStream()
        environment.prs.model.reviewActivityLookup = { _, _ in
            scanStarted.continuation.yield(true)
            for await _ in releaseScan.stream {
                break
            }
            return activity
        }
        // Simulate an existing OS reminder before the new environment has restored its pending index.
        let opening = Task {
            _ = try await environment.prs.model.fetch(Self.first, row: nil)
            openReturned.continuation.yield(true)
        }
        defer { releaseScan.continuation.finish() }
        #expect(await nextEvent(scanStarted.stream) ?? false)
        #expect(await nextEvent(openReturned.stream) ?? false, "The PR must open while the review lookup is suspended")
        #expect(center.request(for: Self.first) != nil)
        releaseScan.continuation.finish()
        try await opening.value
        #expect(await nextEvent(center.removed.stream) == request.identifier)
        #expect(center.request(for: Self.first) == nil)
    }

    @Test func approvalAndRefreshWithoutAnAskOnlyRestoreTheReminderIndexOnce() async throws {
        let center = Notifications()
        let environment = environment(center, activityAt: Self.start.ISO8601Format())
        _ = await environment.prs.refresh(.foreground)
        await environment.askReminders.waitForIdle()
        #expect(center.pendingReads == 1)
        #expect(!environment.prs.model.needsReviewObservation(Self.first))

        _ = try await environment.prs.model.write(.review(.approve, body: "", commit: "head", comments: []), to: Self.first)
        _ = await environment.prs.refresh(.foreground)
        _ = try await environment.prs.model.fetch(Self.first, row: nil)
        await environment.askReminders.waitForIdle()
        #expect(center.pendingReads == 1)
        #expect(center.removals == 0)
        #expect(!environment.prs.model.needsReviewObservation(nil))
    }
}
