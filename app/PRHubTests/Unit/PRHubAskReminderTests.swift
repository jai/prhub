import Foundation
@testable import PRHubCore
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
        var pendingReads = 0
        var removals = 0
        var now = PRHubAskReminderTests.start

        var center: PRHubAskReminders.Center {
            PRHubAskReminders.Center(
                add: {
                    self.additions += 1
                    self.requests[$0.identifier] = $0
                },
                pending: {
                    self.pendingReads += 1
                    return Array(self.requests.values)
                },
                remove: {
                    self.removals += 1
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

    @Test func ordinaryReviewsAndRefreshesDoNoReminderWorkWhenThereAreNone() async {
        let center = Notifications()
        let reminders = center.reminders()
        reminders.reconcile { _ in
            Issue.record("An empty reminder list needs no review lookup")
            return [:]
        }
        await reminders.waitForIdle()
        let initialReads = center.pendingReads
        #expect(initialReads == 1)

        reminders.cancelled(Self.first)
        reminders.observed(Self.first, activityAt: Self.start)
        reminders.reconcile { _ in
            Issue.record("An empty reminder list needs no review lookup")
            return [:]
        }
        await reminders.waitForIdle()
        #expect(center.pendingReads == initialReads)
        #expect(center.removals == 0)
    }

    @Test func anUnrelatedReviewDoesNotReadOrRemoveNotifications() async {
        let center = Notifications()
        let reminders = center.reminders()
        reminders.asked(Self.first, at: Self.start)
        await reminders.waitForIdle()
        let initialReads = center.pendingReads
        reminders.cancelled(Self.second)
        reminders.observed(Self.second, activityAt: Self.start)
        await reminders.waitForIdle()
        #expect(center.pendingReads == initialReads)
        #expect(center.removals == 0)
        #expect(center.request(for: Self.first) != nil)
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
