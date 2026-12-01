import Foundation
@testable import PRKit
import PRKitCore
import Testing

struct PRStackListTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func row(
        _ number: Int,
        repo: String = "acme/web",
        list: String = "review",
        author: String = "mona",
        requestedHoursAgo: Double? = nil,
        stack: PullRequestStack? = nil
    ) -> PullRequestRow {
        let requestedAt = requestedHoursAgo.map {
            Self.now.addingTimeInterval(-$0 * 3600).ISO8601Format()
        }
        return PullRequestRow(
            repo: repo,
            number: number,
            title: "PR #\(number)",
            head: "sha-\(number)",
            revision: "sha-\(number)-main",
            diff: .ready,
            detail: "v-\(number)",
            status: .init(
                list: list, author: author, checks: "passing", review: "required", merge: "clean",
                jaiReview: list == "reviewed" ? "approved" : nil, jaiReviewedAt: nil, requestedAt: requestedAt
            ),
            stack: stack
        )
    }

    @Test func backwardCompatibleDecodingReadsStackAndIgnoresMissingOrInvalidStack() throws {
        let withoutStack = """
        {"repo": "acme/web", "number": 10, "title": "Solo", "head": "h", "revision": "r",
         "diff": "ready", "detail": "d", "status": null}
        """
        let decodedWithout = try JSONDecoder().decode(PullRequestRow.self, from: Data(withoutStack.utf8))
        #expect(decodedWithout.stack == nil)
        #expect(decodedWithout.listPullRequest.stack == nil)

        let withStack = """
        {"repo": "acme/web", "number": 12, "title": "Part 2", "head": "h", "revision": "r",
         "diff": "ready", "detail": "d", "status": null,
         "stack": {"id": "acme/web#11", "position": 2, "total": 4}}
        """
        let decodedWith = try JSONDecoder().decode(PullRequestRow.self, from: Data(withStack.utf8))
        #expect(decodedWith.stack == PullRequestStack(id: "acme/web#11", position: 2, total: 4))
        #expect(decodedWith.listPullRequest.stack == PullRequestStack(id: "acme/web#11", position: 2, total: 4))

        let withInvalidStack = """
        {"repo": "acme/web", "number": 13, "title": "Corrupt stack", "head": "h", "revision": "r",
         "diff": "ready", "detail": "d", "status": null,
         "stack": {"id": "acme/web#11", "position": 5, "total": 4}}
        """
        let decodedInvalid = try JSONDecoder().decode(PullRequestRow.self, from: Data(withInvalidStack.utf8))
        #expect(decodedInvalid.stack == nil)

        let listPullRequestJSON = """
        {"repo": "acme/web", "number": 14, "url": "https://github.com/acme/web/pull/14",
         "title": "Part 4", "state": "open", "found": true,
         "stack": {"id": "acme/web#11", "position": 4, "total": 4}}
        """
        let listPR = try JSONDecoder().decode(PRListPullRequest.self, from: Data(listPullRequestJSON.utf8))
        #expect(listPR.stack == PullRequestStack(id: "acme/web#11", position: 4, total: 4))
    }

    @Test func preservesStackAcrossStatusUpdatesAndLocalAnswer() {
        let stack = PullRequestStack(id: "acme/web#1", position: 2, total: 4)
        let original = row(2, stack: stack)
        let answered = original.answered(PRLocalAnswer(review: "approved", sentAt: "2026-12-01T00:00:00Z", head: "sha-2"))
        #expect(answered.isAnswered)
        #expect(answered.stack == stack)
        #expect(answered.listPullRequest.stack == stack)
    }

    @Test func clustersDisjointStackMembersAtHighestRankedMemberInBaseFirstOrder() {
        let stackA = "acme/web#1"
        let stackB = "acme/api#10"
        // Ordered list:
        // 0: #99 solo (highest rank)
        // 1: #4  stackA pos 4/4 (higher rank than #2!)
        // 2: #50 solo
        // 3: #2  stackA pos 2/4 (disjoint sibling of #4 — #1 and #3 filtered out!)
        // 4: #12 stackB pos 2/3 (only 1 visible member -> stays standalone row!)
        let ordered = [
            row(99, repo: "acme/solo"),
            row(4, stack: PullRequestStack(id: stackA, position: 4, total: 4)),
            row(50, repo: "acme/solo"),
            row(2, stack: PullRequestStack(id: stackA, position: 2, total: 4)),
            row(12, repo: "acme/api", stack: PullRequestStack(id: stackB, position: 2, total: 3)),
        ]

        let entries = PRListPage.clustered(ordered, scope: "Review Pending")
        #expect(entries.count == 4)

        guard case let .row(first) = entries[0] else {
            Issue.record("expected solo #99 at index 0")
            return
        }
        #expect(first.number == 99)

        guard case let .stack(id, stackID, members) = entries[1] else {
            Issue.record("expected clustered stack at index 1 (rank of top visible member #4)")
            return
        }
        #expect(id == "stack:Review Pending:\(stackA)")
        #expect(stackID == stackA)
        #expect(members.map(\.number) == [2, 4], "ordered base-first even though #4 ranked above #2")

        guard case let .row(third) = entries[2] else {
            Issue.record("expected solo #50 at index 2")
            return
        }
        #expect(third.number == 50)

        guard case let .row(fourth) = entries[3] else {
            Issue.record("expected single visible stack member #12 to stay a standalone row")
            return
        }
        #expect(fourth.number == 12)
        #expect(fourth.stack == PullRequestStack(id: stackB, position: 2, total: 3))
    }

    @Test func nonStackedRowsRemainCompletelyUntouched() {
        let rows = [row(10), row(20), row(30)]
        let entries = PRListPage.review.entries(rows)
        #expect(entries.map(\.id) == ["header:Review Pending", "acme/web#10", "acme/web#20", "acme/web#30"])
    }

    @Test func splitStackAcrossPendingAndRecentlyReviewedHasDistinctEntryIDs() {
        let stackID = "acme/web#1"
        let rows = [
            row(4, list: "review", stack: PullRequestStack(id: stackID, position: 4, total: 4)),
            row(2, list: "review", stack: PullRequestStack(id: stackID, position: 2, total: 4)),
            row(3, list: "reviewed", stack: PullRequestStack(id: stackID, position: 3, total: 4)),
            row(1, list: "reviewed", stack: PullRequestStack(id: stackID, position: 1, total: 4)),
        ]
        let entries = PRListPage.review.entries(rows)
        let ids = entries.map(\.id)
        #expect(Set(ids).count == ids.count, "every ForEach entry ID must be unique")
        #expect(ids == [
            "header:Review Pending",
            "stack:Review Pending:acme/web#1",
            "header:Recently Reviewed",
            "stack:Recently Reviewed:acme/web#1",
        ])
    }

    @Test func minePageAlsoClustersStackedPRsBaseFirst() {
        let stackID = "acme/web#20"
        let rows = [
            row(22, list: "mine", stack: PullRequestStack(id: stackID, position: 3, total: 3)),
            row(20, list: "mine", stack: PullRequestStack(id: stackID, position: 1, total: 3)),
            row(21, list: "mine", stack: PullRequestStack(id: stackID, position: 2, total: 3)),
        ]
        let entries = PRListPage.mine.entries(rows)
        #expect(entries.count == 1)
        guard case let .stack(_, _, members) = entries[0] else {
            Issue.record("expected stacked PRs on My PRs to cluster")
            return
        }
        #expect(members.map(\.number) == [20, 21, 22])
    }
}
