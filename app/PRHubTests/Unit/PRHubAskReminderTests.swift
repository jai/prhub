import DurableNetworking
import Foundation
@testable import PRHubCore
@testable import PRKit
import PRKitCore
import PRKitTestSupport
import Testing
import UserNotifications

@MainActor
struct PRHubAskReminderTests {
    private static let first = PullRequestRef(repo: "acme/app", number: 7)
    private static let second = PullRequestRef(repo: "acme/app", number: 8)
    private static let start = Date(timeIntervalSince1970: 1_700_000_000)

    @MainActor
    private final class Notifications {
        var requests: [String: PRHubAskReminders.Request] = [:]
        var delivered: Set<String> = []
        var authorized = true
        var authorizationChecks = 0
        var additions = 0
        var now = PRHubAskReminderTests.start

        var center: PRHubAskReminders.Center {
            PRHubAskReminders.Center(
                add: {
                    self.additions += 1
                    self.requests[$0.identifier] = $0
                },
                pending: { Array(self.requests.values) },
                remove: {
                    self.requests[$0] = nil
                    self.delivered.remove($0)
                },
                clear: {
                    self.requests = [:]
                    self.delivered = []
                }
            )
        }

        func reminders(defaults: InMemoryKeyValueStore = InMemoryKeyValueStore()) -> PRHubAskReminders {
            PRHubAskReminders(
                defaults: defaults, center: center, authorize: {
                    self.authorizationChecks += 1
                    return self.authorized
                }, now: { self.now }
            )
        }

        func request(for ref: PullRequestRef) -> PRHubAskReminders.Request? {
            requests[PRHubAskReminders.Request.identifier(for: ref)]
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
        let resources = UnitResources()
        let settings = resources.defaults()
        let worker = URL(string: "https://fixture.invalid")!
        return PRHubEnvironment.offline(
            config: DeviceConfig(features: [.askAI], login: "octocat"),
            access: PRViewerAccess(baseURL: { worker }, bearer: { "fixture" }, discard: {}),
            worker: worker, isSample: false, usage: resources.usage(), transport: ReviewWorker(activityAt: activityAt),
            storage: resources.storage(settings: settings), build: UnitResources.build,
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

        _ = try await environment.prs.model.ask(question, about: Self.first)
        await environment.askReminders.waitForIdle()
        #expect(center.request(for: Self.first) != nil)
        _ = try await environment.prs.model.fetch(Self.first, row: nil)
        await environment.askReminders.waitForIdle()
        #expect(center.request(for: Self.first) == nil)
    }

    @Test func anAskSchedulesOneReminderAtTheDefaultDelay() async {
        let center = Notifications()
        let reminders = center.reminders()
        reminders.asked(Self.first, at: Self.start)
        await reminders.waitForIdle()
        let request = center.request(for: Self.first)
        #expect(center.requests.count == 1)
        #expect(request.map { $0.ref == Self.first } ?? false)
        #expect(request.map { $0.askedAt == Self.start } ?? false)
        #expect(request.map { $0.seconds == 60 * 60 } ?? false)
        #expect(center.authorizationChecks == 1)
    }

    @Test func aNewAskReplacesTheOldReminderAcrossRepoCapitalization() async {
        let center = Notifications()
        let reminders = center.reminders()
        reminders.asked(Self.first, at: Self.start)
        await reminders.waitForIdle()
        center.now = Self.start.addingTimeInterval(10 * 60)
        let same = PullRequestRef(repo: "ACME/App", number: Self.first.number)
        reminders.asked(same, at: center.now)
        await reminders.waitForIdle()
        let request = center.request(for: Self.first)
        #expect(center.requests.count == 1)
        #expect(request.map { $0.askedAt == center.now } ?? false)
        #expect(request.map { $0.seconds == 60 * 60 } ?? false)
    }

    @Test func aReviewCancelsOnlyItsPRsReminder() async {
        let center = Notifications()
        let reminders = center.reminders()
        reminders.asked(Self.first, at: Self.start)
        reminders.asked(Self.second, at: Self.start)
        await reminders.waitForIdle()
        center.delivered.insert(PRHubAskReminders.Request.identifier(for: Self.first))
        reminders.cancelled(Self.first)
        await reminders.waitForIdle()
        #expect(center.request(for: Self.first) == nil)
        #expect(center.request(for: Self.second) != nil)
        #expect(center.delivered.isEmpty)
    }

    @Test func theDelayIsKeptAndOnlyChangesFutureAsks() async {
        let center = Notifications()
        let settings = InMemoryKeyValueStore()
        let reminders = center.reminders(defaults: settings)
        reminders.asked(Self.first, at: Self.start)
        await reminders.waitForIdle()
        reminders.setDelay(.fifteen)
        reminders.asked(Self.second, at: Self.start)
        await reminders.waitForIdle()
        #expect(center.request(for: Self.first).map { $0.seconds == 3600 } ?? false)
        #expect(center.request(for: Self.second).map { $0.seconds == 900 } ?? false)
        let relaunched = center.reminders(defaults: settings)
        #expect(relaunched.delay == .fifteen)
        #expect(PRHubAskReminders.Delay.allCases.map(\.rawValue) == [0, 15, 30, 60, 120])
    }

    @Test func offClearsPendingAndDeliveredRemindersAndDoesNotAskPermission() async {
        let center = Notifications()
        let settings = InMemoryKeyValueStore()
        let reminders = center.reminders(defaults: settings)
        reminders.asked(Self.first, at: Self.start)
        await reminders.waitForIdle()
        center.delivered.insert(PRHubAskReminders.Request.identifier(for: Self.second))
        reminders.setDelay(.off)
        await reminders.waitForIdle()
        #expect(center.requests.isEmpty)
        #expect(center.delivered.isEmpty)
        let relaunched = center.reminders(defaults: settings)
        #expect(relaunched.delay == .off)
        relaunched.asked(Self.second, at: Self.start)
        await relaunched.waitForIdle()
        #expect(center.requests.isEmpty)
        #expect(center.authorizationChecks == 1)
    }

    @Test func deniedPermissionSchedulesNothing() async {
        let center = Notifications()
        center.authorized = false
        let reminders = center.reminders()
        reminders.asked(Self.first, at: Self.start)
        await reminders.waitForIdle()
        #expect(center.authorizationChecks == 1)
        #expect(center.requests.isEmpty)
    }

    @Test func aRefreshedReviewCancelsOnlyIfItIsLaterThanTheAsk() async {
        let center = Notifications()
        let reminders = center.reminders()
        reminders.asked(Self.first, at: Self.start)
        reminders.asked(Self.second, at: Self.start)
        await reminders.waitForIdle()
        reminders.observed(Self.first, activityAt: Self.start.addingTimeInterval(-1))
        reminders.observed(Self.second, activityAt: Self.start)
        await reminders.waitForIdle()
        #expect(center.requests.count == 2)
        reminders.observed(Self.first, activityAt: Self.start.addingTimeInterval(1))
        await reminders.waitForIdle()
        #expect(center.request(for: Self.first) == nil)
        #expect(center.request(for: Self.second) != nil)
    }

    @Test func refreshReconcilesExistingRequestsAfterRelaunch() async {
        let center = Notifications()
        let settings = InMemoryKeyValueStore()
        let reminders = center.reminders(defaults: settings)
        reminders.asked(Self.first, at: Self.start)
        reminders.asked(Self.second, at: Self.start)
        await reminders.waitForIdle()
        let relaunched = center.reminders(defaults: settings)
        relaunched.reconcile { refs in
            #expect(Set(refs) == [Self.first, Self.second])
            return [Self.first: Self.start.addingTimeInterval(1)]
        }
        await relaunched.waitForIdle()
        #expect(center.request(for: Self.first) == nil)
        #expect(center.request(for: Self.second) != nil)
    }

    @Test func queuedActionsFollowTheOrderTheyWereCalled() async {
        let center = Notifications()
        let reminders = center.reminders()
        reminders.asked(Self.first, at: Self.start)
        reminders.cancelled(Self.first)
        reminders.asked(Self.first, at: Self.start.addingTimeInterval(10))
        reminders.observed(Self.first, activityAt: Self.start.addingTimeInterval(5))
        await reminders.waitForIdle()
        #expect(center.request(for: Self.first).map { $0.askedAt == Self.start.addingTimeInterval(10) } ?? false)
        reminders.cancelled(Self.first)
        await reminders.waitForIdle()
        #expect(center.requests.isEmpty)
    }

    @Test func theDelayRunsFromSendingTheAskEvenIfPermissionTookTime() async {
        let center = Notifications()
        let reminders = center.reminders()
        center.now = Self.start.addingTimeInterval(5 * 60)
        reminders.asked(Self.first, at: Self.start)
        await reminders.waitForIdle()
        #expect(center.request(for: Self.first).map { $0.seconds == 55 * 60 } ?? false)
    }

    @Test func signingOutClearsRemindersAndResetsThePreference() async {
        let center = Notifications()
        let settings = InMemoryKeyValueStore()
        let reminders = center.reminders(defaults: settings)
        reminders.setDelay(.thirty)
        reminders.asked(Self.first, at: Self.start)
        await reminders.waitForIdle()
        center.delivered.insert(PRHubAskReminders.Request.identifier(for: Self.second))
        reminders.clear(resetDelay: true)
        await reminders.waitForIdle()
        #expect(center.requests.isEmpty)
        #expect(center.delivered.isEmpty)
        #expect(reminders.delay == .sixty)
        #expect(center.reminders(defaults: settings).delay == .sixty)
    }

    @Test func theNotificationIsOneShotAndRoutesToTheRightPR() throws {
        let request = PRHubAskReminders.Request(ref: Self.first, askedAt: Self.start, seconds: 60 * 60)
        let notification = request.notificationRequest
        let trigger = try #require(notification.trigger as? UNTimeIntervalNotificationTrigger)
        #expect(!trigger.repeats)
        #expect(trigger.timeInterval == 60 * 60)
        #expect(PRPush(userInfo: notification.content.userInfo).map { $0.openedPullRequest == Self.first } ?? false)
        #expect(PRHubAskReminders.Request(notification: notification) == request)
    }

    @Test func signingOutWhilePermissionIsPendingCannotScheduleAnOldReminder() async throws {
        let center = Notifications()
        let (requests, permission) = AsyncStream<CheckedContinuation<Bool, Never>>.makeStream()
        let reminders = PRHubAskReminders(
            defaults: InMemoryKeyValueStore(), center: center.center,
            authorize: { await withCheckedContinuation { permission.yield($0) } }, now: { center.now }
        )
        reminders.asked(Self.first, at: Self.start)
        var iterator = requests.makeAsyncIterator()
        let pendingAnswer = await iterator.next()
        let answer = try #require(pendingAnswer)
        reminders.clear(resetDelay: true)
        answer.resume(returning: true)
        permission.finish()
        await reminders.waitForIdle()
        #expect(center.additions == 0)
        #expect(center.requests.isEmpty)
    }
}
