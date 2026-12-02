import DurableNetworking
import Foundation
@testable import PRKit
import PRKitCore
import PRKitTestSupport
import Testing

struct PRActiveReviewsTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func row(
        _ number: Int,
        repo: String = "acme/web",
        list: String = "review",
        review: String = "required",
        jaiReview: String? = nil,
        requestedHoursAgo: Double? = nil,
        askChatMinutesAgo: Double? = nil
    ) -> PullRequestRow {
        let requestedAt = requestedHoursAgo.map {
            Self.now.addingTimeInterval(-$0 * 3600).ISO8601Format()
        }
        let askChatAt = askChatMinutesAgo.map {
            Self.now.addingTimeInterval(-$0 * 60).ISO8601Format()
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
                list: list, author: "mona", checks: "passing", review: review, merge: "clean",
                jaiReview: jaiReview, jaiReviewedAt: nil, requestedAt: requestedAt
            ),
            askChatAt: askChatAt
        )
    }

    @Test func decodingReadsAskChatAtAndStaysBackwardCompatible() throws {
        let legacy = """
        {"repo": "acme/web", "number": 10, "title": "Legacy", "head": "h", "revision": "r",
         "diff": "ready", "detail": "d", "status": null}
        """
        let decodedLegacy = try JSONDecoder().decode(PullRequestRow.self, from: Data(legacy.utf8))
        #expect(decodedLegacy.askChatAt == nil)
        #expect(!decodedLegacy.hasAskChat)
        #expect(!decodedLegacy.isActiveReview)

        let withChat = """
        {"repo": "acme/web", "number": 11, "title": "With chat", "head": "h", "revision": "r",
         "diff": "ready", "detail": "d", "askChatAt": "2026-11-06T09:30:00Z",
         "status": {"list": "review", "author": "mona", "checks": "passing", "review": "required", "merge": "clean"}}
        """
        let decodedWithChat = try JSONDecoder().decode(PullRequestRow.self, from: Data(withChat.utf8))
        #expect(decodedWithChat.askChatAt == "2026-11-06T09:30:00Z")
        #expect(decodedWithChat.hasAskChat)
        #expect(decodedWithChat.askChatDate != nil)
        #expect(decodedWithChat.isActiveReview)
    }

    @Test func activeReviewExcludesMergedApprovedAndNoChatRows() {
        let openWithChat = row(1, list: "review", review: "required", askChatMinutesAgo: 15)
        let changesRequestedWithChat = row(
            2, list: "reviewed", review: "changes_requested", jaiReview: "changes_requested", askChatMinutesAgo: 30
        )
        let mineWithChat = row(3, list: "mine", review: "none", askChatMinutesAgo: 45)
        let approvedByDecision = row(4, list: "review", review: "approved", askChatMinutesAgo: 5)
        let approvedByViewer = row(5, list: "reviewed", review: "required", jaiReview: "approved", askChatMinutesAgo: 5)
        let mergedWithChat = row(6, list: "merged", review: "required", askChatMinutesAgo: 5)
        let noChat = row(7, list: "review", review: "required", askChatMinutesAgo: nil)

        #expect(PRListPage.active.holds(openWithChat))
        #expect(PRListPage.active.holds(changesRequestedWithChat))
        #expect(PRListPage.active.holds(mineWithChat))
        #expect(!PRListPage.active.holds(approvedByDecision))
        #expect(!PRListPage.active.holds(approvedByViewer))
        #expect(!PRListPage.active.holds(mergedWithChat))
        #expect(!PRListPage.active.holds(noChat))

        // Optimistic local approval immediately removes the PR from Active reviews while preserving askChatAt.
        let locallyApproved = openWithChat.answered(
            PRLocalAnswer(review: "approved", sentAt: Self.now.ISO8601Format(), head: openWithChat.head)
        )
        #expect(locallyApproved.hasAskChat)
        #expect(!PRListPage.active.holds(locallyApproved))
    }

    @Test func orderedActiveSortsByNewestAskChatFirstAndEntriesUseActiveReviewsHeader() {
        let olderChat = row(10, repo: "acme/api", requestedHoursAgo: 40, askChatMinutesAgo: 120)
        let newerChat = row(11, repo: "acme/web", requestedHoursAgo: 2, askChatMinutesAgo: 5)
        let midChat = row(12, repo: "acme/web", requestedHoursAgo: 10, askChatMinutesAgo: 30)

        let ordered = PRListPage.orderedActive([olderChat, midChat, newerChat], now: Self.now)
        #expect(ordered.map(\.number) == [11, 12, 10])

        let ungrouped = PRListPage.active.entries(ordered, grouping: .none)
        #expect(ungrouped.map(\.id) == [
            "header:Active Reviews",
            "acme/web#11",
            "acme/web#12",
            "acme/api#10",
        ])

        let byRepo = PRListPage.active.entries(ordered, grouping: .repo)
        #expect(byRepo.map(\.id) == [
            "header:acme/web",
            "acme/web#11",
            "acme/web#12",
            "header:acme/api",
            "acme/api#10",
        ])
    }

    @Test func withAskChatKeepsNewerTimestamp() {
        let older = Self.now.addingTimeInterval(-3600).ISO8601Format()
        let newer = Self.now.addingTimeInterval(-60).ISO8601Format()
        let base = row(20, askChatMinutesAgo: 1)

        #expect(base.withAskChat(at: older).askChatAt == base.askChatAt)
        #expect(row(21, askChatMinutesAgo: 60).withAskChat(at: newer).askChatAt == newer)
    }

    @MainActor @Test func modelNoteAskChatAndEmptyStatesWorkAsExpected() {
        let model = PRsModel(
            client: PRViewerClient(access: .offline, transport: UnexpectedTransport()),
            storage: .inMemory(),
            network: PRNetwork(isOnline: true)
        )
        let serverAt = Self.now.addingTimeInterval(-600).ISO8601Format()
        model.rows = [row(42, askChatMinutesAgo: 10), row(43, askChatMinutesAgo: nil)]

        let refWithServer = PullRequestRef(repo: "acme/web", number: 42)
        let refWithoutServer = PullRequestRef(repo: "acme/web", number: 43)

        // Hydrating an already-marked server row does not overwrite its timestamp with a newer local one.
        model.noteAskChat(on: refWithServer, at: Self.now, onlyIfMissing: true)
        #expect(model.localAskChats[refWithServer.normalizedAskKey] == nil)

        // Sending a new question updates localAskChats immediately.
        model.noteAskChat(on: refWithoutServer, at: Self.now)
        #expect(model.localAskChats[refWithoutServer.normalizedAskKey] == Self.now.ISO8601Format())

        // Empty state distinguishes zero active reviews from org/repo filtering.
        #expect(
            model.emptyState(on: .active, showsMerged: false, pageIsEmpty: true, hasAnyActiveReviews: false)
                == .noActiveReviews
        )
        #expect(
            model.emptyState(on: .active, showsMerged: false, pageIsEmpty: true, hasAnyActiveReviews: true)
                == .filteredOut
        )
        #expect(model.rows.first?.askChatAt == serverAt)
    }

    @Test func askActivityWordsIncludeRelativeAgeWhenKnown() {
        let ref = PullRequestRef(repo: "acme/web", number: 412)
        let withTime = PRAskActivity(ref: ref, phase: .active, updatedAt: Self.now.addingTimeInterval(-12 * 60))
        let withoutTime = PRAskActivity(ref: ref, phase: .active)

        #expect(withTime.words(now: Self.now) == "Active chat · 12m")
        #expect(withoutTime.words(now: Self.now) == "Active chat")
    }
}
