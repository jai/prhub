import Foundation
import Observation
import PRKitCore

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
        let ref: PullRequestRef
        let askedAt: Date
        let seconds: TimeInterval

        static func identifier(for ref: PullRequestRef) -> String {
            "prhub.ask-followup.\(ref.repo.lowercased())#\(ref.number)"
        }

        var identifier: String { Self.identifier(for: ref) }
    }

    struct Center {
        let add: @MainActor (Request) async -> Void
        let pending: @MainActor () async -> [Request]
        let remove: @MainActor (String) -> Void
        let clear: @MainActor () async -> Void

        static var disabled: Self {
            Self(add: { _ in }, pending: { [] }, remove: { _ in }, clear: {})
        }

        static var live: Self { .disabled }
    }

    public private(set) var delay: Delay = .sixty

    init(
        defaults _: any PRKeyValueStore, center _: Center, authorize _: @escaping @MainActor () async -> Bool,
        now _: @escaping @MainActor () -> Date = { .now },
        interval _: @escaping @MainActor (Delay) -> TimeInterval = { TimeInterval($0.rawValue * 60) }
    ) {}

    public func setDelay(_: Delay) {}

    func asked(_: PullRequestRef, at _: Date) {}

    func cancelled(_: PullRequestRef) {}

    func observed(_: PullRequestRef, activityAt _: Date) {}

    func reconcile(_: @escaping @MainActor ([PullRequestRef]) -> [PullRequestRef: Date]) {}

    func clear(resetDelay _: Bool = false) {}

    func waitForIdle() async {}
}
