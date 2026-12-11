import Foundation

extension PullRequestDetail {
    struct MergeDetails: Decodable, Sendable {
        struct Check: Decodable, Sendable {
            let name: String
            let state: String
        }

        let mergeable: String
        let reviewDecision: String?
        let checks: [Check]
        let queue: String?
        let branchRules: [String]
    }

    /// What GitHub reports about this PR. The app's review label may also reflect PolicyBot.
    var mergeBlockReasons: [String] {
        guard state != "closed", state != "merged" else {
            return []
        }
        var reasons: [String] = []
        if state == "draft" || mergeState == "DRAFT" {
            reasons.append("This pull request is a draft.")
        }
        if mergeDetails?.mergeable == "CONFLICTING" || mergeState == "DIRTY" {
            reasons.append("This pull request has merge conflicts.")
        }
        if mergeState == "BEHIND" {
            reasons.append("This branch must be brought up to date with \(base).")
        }
        if let review = reviewBlockReason {
            reasons.append(review)
        }
        reasons += requiredCheckBlockReasons
        if hasOpenRequiredConversations {
            reasons.append("Resolve the open review conversations before merging.")
        }
        if mergeDetails?.queue == "queued" {
            reasons.append("This pull request is waiting in the merge queue.")
        }
        if reasons.isEmpty, !["CLEAN", "HAS_HOOKS", "UNSTABLE"].contains(mergeState) {
            reasons.append("GitHub doesn't say why")
        }
        return reasons
    }

    /// Rules on the target branch don't identify which rule this PR fails.
    var mergeBranchRules: [String] {
        guard let mergeDetails else {
            return []
        }
        var rules = mergeDetails.branchRules.compactMap { rule -> String? in
            switch rule {
            case "signedCommits":
                hasUnverifiedCommits == true
                    ? "Commits must have verified signatures. This pull request has commits without verified signatures."
                    : "Commits must have verified signatures."
            case "linearHistory": "The branch must have a linear history. Merge commits aren't allowed."
            case "upToDate": "The pull request branch must be up to date."
            case "resolvedConversations" where !hasOpenRequiredConversations: "Review conversations must be resolved."
            case "other" where mergeState == "BLOCKED": "Other branch rules may also apply."
            default: nil
            }
        }
        if mergeDetails.queue == "required" {
            rules.append("This branch requires pull requests to go through the merge queue.")
        }
        return rules
    }

    private var hasOpenRequiredConversations: Bool {
        mergeDetails?.branchRules.contains("resolvedConversations") == true
            && reviewThreads.nodes.contains { !$0.isResolved }
    }

    private var reviewBlockReason: String? {
        let decision: String?
        if let mergeDetails {
            decision = mergeDetails.reviewDecision
        } else {
            decision = policy == nil || reviewDecision == "CHANGES_REQUESTED" ? reviewDecision : nil
        }
        switch decision {
        case "CHANGES_REQUESTED":
            let logins = changeRequesters ?? (reviewers ?? []).filter { $0.state == "CHANGES_REQUESTED" }.map(\.login)
            let names = Set(logins).sorted()
            if names.isEmpty {
                return "Changes were requested."
            }
            return "Changes requested by \(names.formatted(.list(type: .and)))."
        case "REVIEW_REQUIRED":
            return "Required approvals are still missing."
        default:
            return nil
        }
    }

    private var requiredCheckBlockReasons: [String] {
        // Older Workers only include observed head checks. An unknown required flag isn't evidence.
        let checks = mergeDetails?.checks ?? (self.checks + [policy?.check].compactMap(\.self))
            .filter { $0.required == true }
            .map { MergeDetails.Check(name: $0.name, state: $0.state) }
        return checks.compactMap { check in
            switch check.state {
            case "failure": "Required check \(check.name) failed."
            case "pending": "Required check \(check.name) is still running."
            case "missing": "Required check \(check.name) hasn't reported yet."
            default: nil
            }
        }
    }
}
