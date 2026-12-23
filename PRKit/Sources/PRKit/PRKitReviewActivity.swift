import Foundation
import PRKitCore

/// The user's review activity, for a host that needs to follow up on an Ask.
public enum PRKitReviewActivity: Equatable, Sendable {
    case asked(PullRequestRef, Date)
    case acted(PullRequestRef)
    case observed(PullRequestRef, Date)
    case refreshed([PullRequestRow])
}

extension PullRequestDetail {
    func latestReviewActivity(by _: String) -> Date? {
        nil
    }
}
