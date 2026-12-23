import Foundation
import Observation
import os
import PRKitCore
import UserNotifications

/// Follow-up reminders for the PRs this device's user has asked AI about. The OS owns each pending request, including
/// the time of its Ask, so a reminder survives app termination without a second store or a background process.
@MainActor
@Observable
public final class PRHubAskReminders {
    public enum Delay: Int, CaseIterable, Sendable {
        case off = 0
        case fifteen = 15
        case thirty = 30
        case sixty = 60
        case oneTwenty = 120
    }

    struct Request: Equatable {
        static let prefix = "prhub.ask-followup."

        let ref: PullRequestRef
        let askedAt: Date
        let seconds: TimeInterval

        static func identifier(for ref: PullRequestRef) -> String {
            "\(prefix)\(ref.repo.lowercased())#\(ref.number)"
        }

        var identifier: String {
            Self.identifier(for: ref)
        }
    }

    /// Notification Center is the only reminder store. Tests stand in for these operations without requesting OS permission.
    struct Center {
        let add: @MainActor (Request) async -> Void
        let pending: @MainActor () async -> [Request]
        let remove: @MainActor (String) -> Void
        let clear: @MainActor () async -> Void

        static var disabled: Self {
            Self(add: { _ in }, pending: { [] }, remove: { _ in }, clear: {})
        }

        static var live: Self {
            Self(
                add: { request in
                    let center = UNUserNotificationCenter.current()
                    // The pending request is replaced atomically by the same identifier. Clear an old delivered alert too.
                    center.removeDeliveredNotifications(withIdentifiers: [request.identifier])
                    do {
                        try await center.add(request.notificationRequest)
                    } catch {
                        Logger(subsystem: "PRHub", category: "ask-reminder").error("Could not schedule the Ask reminder")
                    }
                },
                pending: {
                    await UNUserNotificationCenter.current().pendingNotificationRequests()
                        .compactMap(Request.init(notification:))
                },
                remove: { identifier in
                    guard identifier.hasPrefix(Request.prefix) else {
                        return
                    }
                    let center = UNUserNotificationCenter.current()
                    center.removePendingNotificationRequests(withIdentifiers: [identifier])
                    center.removeDeliveredNotifications(withIdentifiers: [identifier])
                },
                clear: {
                    let center = UNUserNotificationCenter.current()
                    let pending = await center.pendingNotificationRequests().map(\.identifier)
                    let delivered = await center.deliveredNotifications().map(\.request.identifier)
                    let identifiers = Array(Set(pending + delivered).filter { $0.hasPrefix(Request.prefix) })
                    center.removePendingNotificationRequests(withIdentifiers: identifiers)
                    center.removeDeliveredNotifications(withIdentifiers: identifiers)
                }
            )
        }
    }

    public private(set) var delay: Delay

    @ObservationIgnored private let defaults: any PRKeyValueStore
    @ObservationIgnored private let center: Center
    @ObservationIgnored private let authorize: @MainActor () async -> Bool
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let interval: @MainActor (Delay) -> TimeInterval
    @ObservationIgnored private var tail: Task<Void, Never>?
    @ObservationIgnored private var intents: [String: Intent] = [:]
    /// The OS is authoritative. Load its pending requests once per launch, then keep this index as we add and remove
    /// them. A refresh rechecks it only while there are outstanding reminders, so ordinary review activity is free.
    @ObservationIgnored private var pending: [String: Request]?
    private static let delayKey = "prhubAskFollowUpMinutes"

    /// Permission or adding the OS request can suspend. A later Ask, review, or sign-out invalidates older work at once.
    private struct Intent: Equatable {
        let id = UUID()
        let askedAt: Date
    }

    init(
        defaults: any PRKeyValueStore, center: Center, authorize: @escaping @MainActor () async -> Bool,
        now: @escaping @MainActor () -> Date = { .now },
        interval: @escaping @MainActor (Delay) -> TimeInterval = { TimeInterval($0.rawValue * 60) }
    ) {
        self.defaults = defaults
        self.center = center
        self.authorize = authorize
        self.now = now
        self.interval = interval
        delay = (defaults.object(forKey: Self.delayKey) as? Int).flatMap(Delay.init(rawValue:)) ?? .sixty
        if delay == .off {
            clear()
        }
    }

    public func setDelay(_ value: Delay) {
        delay = value
        defaults.set(value.rawValue, forKey: Self.delayKey)
        if value == .off {
            clear()
        }
    }

    func asked(_ ref: PullRequestRef, at askedAt: Date) {
        let selectedDelay = delay
        guard selectedDelay != .off else {
            return
        }
        let identifier = Request.identifier(for: ref)
        let intent = Intent(askedAt: askedAt)
        intents[identifier] = intent
        enqueue { [weak self] in
            await self?.schedule(ref, identifier: identifier, intent: intent, delay: selectedDelay)
        }
    }

    private func schedule(_ ref: PullRequestRef, identifier: String, intent: Intent, delay: Delay) async {
        guard intents[identifier] == intent else {
            return
        }
        defer {
            if intents[identifier] == intent {
                intents[identifier] = nil
            }
        }
        await loadPending()
        guard intents[identifier] == intent else {
            return
        }
        let allowed = await authorize()
        guard intents[identifier] == intent else {
            return
        }
        guard allowed else {
            remove(identifier)
            return
        }
        let remaining = max(1, interval(delay) - now().timeIntervalSince(intent.askedAt))
        let request = Request(ref: ref, askedAt: intent.askedAt, seconds: remaining)
        await center.add(request)
        pending?[identifier] = request
        if intents[identifier] != intent {
            remove(identifier)
        }
    }

    /// An unknown index needs one restoration from Notification Center. Once empty, no PR requires inspection.
    func needsObservation(for ref: PullRequestRef?) -> Bool {
        guard delay != .off else {
            return false
        }
        guard let pending else {
            return true
        }
        if let ref {
            let identifier = Request.identifier(for: ref)
            return pending[identifier] != nil || intents[identifier] != nil
        }
        return !pending.isEmpty || !intents.isEmpty
    }

    func cancelled(_ ref: PullRequestRef) {
        guard needsObservation(for: ref) else {
            return
        }
        let identifier = Request.identifier(for: ref)
        intents[identifier] = nil
        enqueue { [weak self] in
            guard let self else { return }
            await loadPending()
            if pending?[identifier] != nil {
                remove(identifier)
            }
        }
    }

    func observed(_ ref: PullRequestRef, activityAt: Date) {
        guard needsObservation(for: ref) else {
            return
        }
        let identifier = Request.identifier(for: ref)
        if let intent = intents[identifier], activityAt > intent.askedAt {
            intents[identifier] = nil
        }
        enqueue { [weak self] in
            guard let self else { return }
            await loadPending()
            if let request = pending?[identifier], activityAt > request.askedAt {
                remove(identifier)
            }
        }
    }

    /// Check only the outstanding PRs, including requests made before this launch. An unrelated or older action is ignored.
    func reconcile(_ latest: @escaping @MainActor ([PullRequestRef]) async -> [PullRequestRef: Date]) {
        guard needsObservation(for: nil) else {
            return
        }
        enqueue { [weak self] in
            guard let self else { return }
            // Load once, or refresh a nonempty index to forget alarms already delivered by the OS.
            if pending == nil || pending?.isEmpty == false {
                await loadPending(refresh: true)
            }
            guard let requests = pending, !requests.isEmpty else {
                return
            }
            let reviewDates = await latest(requests.values.map(\.ref))
            let latestByIdentifier = Dictionary(
                reviewDates.map { (Request.identifier(for: $0.key), $0.value) }, uniquingKeysWith: max
            )
            for request in requests.values {
                if let reviewedAt = latestByIdentifier[request.identifier], reviewedAt > request.askedAt {
                    remove(request.identifier)
                }
            }
        }
    }

    private func loadPending(refresh: Bool = false) async {
        guard pending == nil || refresh else { return }
        pending = Dictionary(
            await center.pending().map { ($0.identifier, $0) }, uniquingKeysWith: { _, newest in newest }
        )
    }

    private func remove(_ identifier: String) {
        center.remove(identifier)
        pending?[identifier] = nil
    }

    /// Account removal forgets the user's choice as well as their reminders. Off keeps the choice and clears only reminders.
    func clear(resetDelay: Bool = false) {
        intents.removeAll()
        if resetDelay {
            delay = .sixty
            defaults.removeObject(forKey: Self.delayKey)
        }
        enqueue { [center, weak self] in
            await center.clear()
            self?.pending = [:]
        }
    }

    private func enqueue(_ operation: @escaping @MainActor () async -> Void) {
        let previous = tail
        tail = Task {
            await previous?.value
            await operation()
        }
    }

    func waitForIdle() async {
        await tail?.value
    }
}

extension PRHubAskReminders.Request {
    /// Use the PRPush route shared by other alerts. Only the PR's reference and Ask timestamp are needed.
    var notificationRequest: UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = "PR review reminder"
        content.body = "You asked AI about \(ref.repo)#\(ref.number). Ready to review?"
        content.sound = .default
        content.userInfo = [
            "reason": "pr_alert", "kind": "ask_followup",
            "pr": ["repo": ref.repo, "number": ref.number], "askedAt": askedAt.timeIntervalSince1970,
        ]
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)
        return UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
    }

    init?(notification: UNNotificationRequest) {
        let userInfo = notification.content.userInfo
        guard userInfo["kind"] as? String == "ask_followup",
              let ref = PRPush(userInfo: userInfo)?.openedPullRequest,
              notification.identifier == Self.identifier(for: ref),
              let askedAt = userInfo["askedAt"] as? NSNumber, askedAt.doubleValue.isFinite,
              let trigger = notification.trigger as? UNTimeIntervalNotificationTrigger
        else {
            return nil
        }
        self.init(ref: ref, askedAt: Date(timeIntervalSince1970: askedAt.doubleValue), seconds: trigger.timeInterval)
    }
}
