import Foundation
import PRKitCore
import PRKitDesign

public extension PullRequestStatus {
    /// Merged or closed alone. Open: its checks, its review, then what stands in the merge's way — `Blocked` only
    /// where neither of the others shows why. A draft says so first and leaves the merge out: it cannot merge.
    var statusMarks: [PrStatusMark] {
        Self.marks(state: state, checks: checks, review: review, merge: merge)
    }

    /// What a list says under a PR's title: `statusMarks` without the state, which has its own place. A merged or closed
    /// PR has none, and a draft keeps Conflicts.
    var signalMarks: [PrStatusMark] {
        switch state {
        case .merged, .closed, nil: []
        case .open: statusMarks
        case .draft: [checks?.mark, review?.mark, merge == .conflicting ? merge?.mark : nil].compactMap(\.self)
        }
    }

    static func marks(state: State?, checks: Checks?, review: Review?, merge: Merge?) -> [PrStatusMark] {
        switch state {
        case .merged: return [PrStatusMark(symbol: AppIcon.merged.symbol, text: "Merged", tone: .merged)]
        case .closed: return [PrStatusMark(symbol: AppIcon.closed.symbol, text: "Closed", tone: .quiet)]
        case nil: return []
        case .open, .draft: break
        }
        let draft = state == .draft ? PrStatusMark(symbol: AppIcon.draft.symbol, text: "Draft", tone: .quiet) : nil
        let blockedShown = review == .required || checks == .failing || checks == .pending
        let merge = state == .draft || (merge == .blocked && blockedShown) ? nil : merge?.mark
        return [draft, checks?.mark, review?.mark, merge].compactMap(\.self)
    }
}

public extension PullRequestStatus.Checks {
    var mark: PrStatusMark? {
        switch self {
        case .passing: PrStatusMark(symbol: AppIcon.checksPass.symbol, text: "Checks pass", tone: .good)
        case .failing: PrStatusMark(symbol: AppIcon.checksFail.symbol, text: "Checks fail", tone: .bad)
        case .pending: PrStatusMark(symbol: AppIcon.checksRunning.symbol, text: "Checks running", tone: .waiting)
        case .noChecks: nil
        }
    }
}

public extension PullRequestStatus.Review {
    var mark: PrStatusMark? {
        switch self {
        case .approved: PrStatusMark(symbol: AppIcon.reviewApproved.symbol, text: "Approved", tone: .good)
        case .changesRequested:
            PrStatusMark(symbol: AppIcon.reviewChangesRequested.symbol, text: "Changes requested", tone: .bad)
        case .required:
            PrStatusMark(symbol: AppIcon.reviewNeeded.symbol, text: "Needs review", tone: .quiet)
        case .noReview: nil
        }
    }
}

public extension PullRequestStatus.Merge {
    /// GitHub's merge state; `unstable` (a check that is not required failing or running) is left to the checks.
    var mark: PrStatusMark? {
        switch self {
        case .clean: PrStatusMark(symbol: AppIcon.merged.symbol, text: "Ready to merge", tone: .good)
        case .behind: PrStatusMark(symbol: AppIcon.outOfDate.symbol, text: "Out of date", tone: .waiting)
        case .blocked: PrStatusMark(symbol: AppIcon.blocked.symbol, text: "Blocked", tone: .quiet)
        case .conflicting: PrStatusMark(symbol: AppIcon.conflicts.symbol, text: "Conflicts", tone: .bad)
        case .unstable, .unknown: nil
        }
    }
}

public extension PRListPullRequest {
    /// Semantic leading stripe tone for PR queue cards, making triage state scannable in under a second:
    /// red for failing checks, requested changes, conflicts, viewer blocking or past SLA;
    /// amber for pending checks, out-of-date branches or re-requested reviews;
    /// green for ready-to-merge or approved open PRs; purple for merged PRs.
    func triageAccentTone(now: Date = .now) -> PrStatusMark.Tone? {
        switch status.state {
        case .merged:
            return .merged
        case .closed, .draft, nil:
            return nil
        case .open:
            break
        }
        if status.checks == .failing || status.review == .changesRequested || status.merge == .conflicting
            || isBlockedByJai || pastSLA(now: now) != nil
        {
            return .bad
        }
        if status.checks == .pending || status.merge == .behind || (jaiReview != nil && jaiReviewRequested == true) {
            return .waiting
        }
        if status.merge == .clean || status.review == .approved {
            return .good
        }
        return nil
    }
}
