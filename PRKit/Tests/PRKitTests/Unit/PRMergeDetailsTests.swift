import Foundation
@testable import PRKit
import Testing

struct PRMergeDetailsTests {
    @Test(arguments: [
        ("BEHIND", ["This branch must be brought up to date with main."]),
        ("BLOCKED", ["GitHub doesn't say why"]),
        ("CLEAN", []),
        ("DIRTY", ["This pull request has merge conflicts."]),
        ("DRAFT", ["This pull request is a draft."]),
        ("HAS_HOOKS", []),
        ("UNKNOWN", ["GitHub doesn't say why"]),
        ("UNSTABLE", []),
        ("FUTURE_STATE", ["GitHub doesn't say why"]),
    ])
    func mapsEachMergeState(state: String, expected: [String]) throws {
        #expect(try detail(mergeState: state).mergeBlockReasons == expected)
    }

    @Test func listsEveryKnownBlocker() throws {
        let blocked = try detail(state: "draft", fields: #"""
        ,"changeRequesters":["reviewer-one"],"mergeDetails":{
          "mergeable":"CONFLICTING","reviewDecision":"CHANGES_REQUESTED","queue":"queued",
          "checks":[{"name":"build","state":"failure"},{"name":"lint","state":"missing"},{"name":"test","state":"pending"}],
          "branchRules":["signedCommits","linearHistory","upToDate"]
        }
        """#)
        #expect(blocked.mergeBlockReasons == [
            "This pull request is a draft.",
            "This pull request has merge conflicts.",
            "Changes requested by reviewer-one.",
            "Required check build failed.",
            "Required check lint hasn't reported yet.",
            "Required check test is still running.",
            "This pull request is waiting in the merge queue.",
        ])
        #expect(blocked.mergeBranchRules == [
            "Commits must have verified signatures.",
            "The branch must have a linear history. Merge commits aren't allowed.",
            "The pull request branch must be up to date.",
        ])
    }

    @Test func rawGitHubDecisionIdentifiesMissingApprovals() throws {
        let blocked = try detail(reviewDecision: #""APPROVED""#, fields: #"""
        ,"mergeDetails":{"mergeable":"MERGEABLE","reviewDecision":"REVIEW_REQUIRED","queue":"required","checks":[],"branchRules":[]}
        """#)
        #expect(blocked.mergeBlockReasons == ["Required approvals are still missing."])
        #expect(blocked.mergeBranchRules == ["This branch requires pull requests to go through the merge queue."])
    }

    @Test func aConfiguredRuleAloneDoesNotExplainTheBlock() throws {
        let blocked = try detail(reviewDecision: #""REVIEW_REQUIRED""#, fields: #"""
        ,"mergeDetails":{"mergeable":"MERGEABLE","reviewDecision":null,"queue":"required","checks":[],
                         "branchRules":["signedCommits","other"]}
        """#)
        #expect(blocked.mergeBlockReasons == ["GitHub doesn't say why"])
        #expect(blocked.mergeBranchRules == [
            "Commits must have verified signatures.",
            "Other branch rules may also apply.",
            "This branch requires pull requests to go through the merge queue.",
        ])
    }

    @Test func showsObservedCommitsWithoutVerifiedSignaturesWithTheSignatureRule() throws {
        let blocked = try detail(fields: #"""
        ,"hasUnverifiedCommits":true,
        "mergeDetails":{"mergeable":"MERGEABLE","reviewDecision":null,"queue":null,"checks":[],"branchRules":["signedCommits"]}
        """#)
        #expect(blocked.mergeBranchRules == [
            "Commits must have verified signatures. This pull request has commits without verified signatures.",
        ])
    }

    @Test func anotherBranchRuleIsAcknowledgedAlongsideAKnownBlocker() throws {
        let blocked = try detail(fields: #"""
        ,"mergeDetails":{"mergeable":"MERGEABLE","reviewDecision":null,"queue":null,
                         "checks":[{"name":"integration","state":"failure"}],"branchRules":["other"]}
        """#)
        #expect(blocked.mergeBlockReasons == ["Required check integration failed."])
        #expect(blocked.mergeBranchRules == ["Other branch rules may also apply."])
    }

    @Test(arguments: [false, true])
    func conversationRuleOnlyExplainsTheBlockWithAnOpenThread(resolved: Bool) throws {
        let blocked = try detail(fields: #"""
        ,"mergeDetails":{"mergeable":"MERGEABLE","reviewDecision":null,"queue":null,"checks":[],
                         "branchRules":["resolvedConversations","other"]}
        """#, threads: """
        {"id":"thread","isResolved":\(resolved),"path":"src/app.ts","diffSide":"RIGHT","comments":{"nodes":[]}}
        """)
        if resolved {
            #expect(blocked.mergeBlockReasons == ["GitHub doesn't say why"])
            #expect(blocked.mergeBranchRules == ["Review conversations must be resolved.", "Other branch rules may also apply."])
        } else {
            #expect(blocked.mergeBlockReasons == ["Resolve the open review conversations before merging."])
            #expect(blocked.mergeBranchRules == ["Other branch rules may also apply."])
        }
    }

    @Test func olderDetailsUseOnlyKnownRequiredChecksAndStandingReviewers() throws {
        let blocked = try detail(reviewDecision: #""CHANGES_REQUESTED""#, fields: #"""
        ,"reviewers":[{"login":"reviewer-one","state":"CHANGES_REQUESTED"},{"login":"reviewer-two","state":"APPROVED"}]
        """#, checks: """
        {"name":"build","state":"failure","required":true},{"name":"lint","state":"failure","required":false},
        {"name":"unknown","state":"failure"},{"name":"skipped","state":"skipped","required":true}
        """)
        #expect(blocked.mergeBlockReasons == ["Changes requested by reviewer-one.", "Required check build failed."])
    }

    @Test(arguments: ["closed", "merged"])
    func closedPullRequestsHaveNoBlockReasons(state: String) throws {
        #expect(try detail(state: state, reviewDecision: #""REVIEW_REQUIRED""#).mergeBlockReasons.isEmpty)
    }

    private func detail(
        state: String = "open", mergeState: String = "BLOCKED", reviewDecision: String = "null",
        fields: String = "", checks: String = "", threads: String = ""
    ) throws -> PullRequestDetail {
        try PullRequestDetail.decode(Data("""
        {"url":"https://example.com/pull/7","state":"\(state)","head":"h","base":"main","headBranch":"b",
        "isAuthor":false,"body":"","additions":0,"deletions":0,"changedFiles":0,"reviewDecision":\(reviewDecision),
        "mergeState":"\(mergeState)","labels":[],"checks":[\(checks)],"comments":{"nodes":[]},"reviews":{"nodes":[]},
        "reviewThreads":{"nodes":[\(threads)]}\(fields)}
        """.utf8))
    }
}
