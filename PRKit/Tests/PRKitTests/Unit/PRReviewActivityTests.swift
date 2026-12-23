import Foundation
@testable import PRKit
import PRKitTestSupport
import Testing

struct PRReviewActivityTests {
    private static let viewer = "octocat"

    private struct ReviewFileStore: PRFileStore {
        let file: String
        let storage = InMemoryFileStore()

        func read(_ name: String) -> Data? {
            if name == file {
                #expect(!Thread.isMainThread, "Reminder reconciliation must not read PR detail on the main thread")
            }
            return storage.read(name)
        }

        func write(_ data: Data, to name: String) throws {
            try storage.write(data, to: name)
        }

        func remove(_ name: String) {
            storage.remove(name)
        }

        func exists(_ name: String) -> Bool {
            storage.exists(name)
        }

        func names() -> [String] {
            storage.names()
        }

        func modified(_ name: String) -> Date? {
            storage.modified(name)
        }
    }

    private func detail(comments: String = "", reviews: String = "", replies: String = "") throws -> PullRequestDetail {
        try PullRequestDetail.decode(detailData(comments: comments, reviews: reviews, replies: replies))
    }

    private func detailData(comments: String = "", reviews: String = "", replies: String = "") -> Data {
        Data("""
        {
          "id":"PR_1","url":"https://github.com/acme/app/pull/7","head":"head","base":"main","headBranch":"feature",
          "author":null,"isAuthor":false,"body":"","additions":0,"deletions":0,"changedFiles":0,
          "reviewDecision":null,"mergeState":"CLEAN","labels":[],"checks":[],
          "comments":{"nodes":[\(comments)]},"reviews":{"nodes":[\(reviews)]},
          "reviewThreads":{"nodes":[{"id":"thread","isResolved":false,"path":"README.md","line":1,
          "diffSide":"RIGHT","comments":{"nodes":[\(replies)]}}]},"title":null
        }
        """.utf8)
    }

    private func comment(_ author: String, at date: String) -> String {
        """
        {"id":"comment","author":{"login":"\(author)"},"body":"Comment","createdAt":"\(date)"}
        """
    }

    private func review(_ author: String, state: String, at date: String) -> String {
        """
        {"id":"review","author":{"login":"\(author)"},"state":"\(state)","body":"","submittedAt":"\(date)"}
        """
    }

    @Test(arguments: ["APPROVED", "CHANGES_REQUESTED", "COMMENTED"])
    func aPublishedReviewByTheViewerIsActivity(_ verdict: String) throws {
        let date = "2026-01-01T12:30:00Z"
        let read = try detail(reviews: review("OCTOCAT", state: verdict, at: date))
        let expected = try Date(date, strategy: .iso8601)
        #expect(read.latestReviewActivity(by: Self.viewer).map { $0 == expected } ?? false)
    }

    @Test func anExternalCommentAndAThreadReplyCountButOthersDoNot() throws {
        let date = "2026-01-01T12:30:00Z"
        let read = try detail(
            comments: comment(Self.viewer, at: "2026-01-01T12:10:00Z"),
            reviews: review("someone-else", state: "APPROVED", at: "2026-01-01T13:00:00Z"),
            replies: comment(Self.viewer, at: date)
        )
        let expected = try Date(date, strategy: .iso8601)
        #expect(read.latestReviewActivity(by: Self.viewer).map { $0 == expected } ?? false)
    }

    @Test func aPendingReviewAndOtherUsersAreNotActivity() throws {
        let date = "2026-01-01T12:30:00Z"
        let read = try detail(
            comments: comment("someone-else", at: date),
            reviews: review(Self.viewer, state: "PENDING", at: date)
        )
        #expect(read.latestReviewActivity(by: Self.viewer) == nil)
    }

    @Test func aListReviewTimestampCanIncludeFractionalSeconds() {
        let row = PullRequestRow(
            repo: "acme/app", number: 7, title: "Fixture", head: "head", revision: "revision", diff: .ready,
            detail: "detail", status: .init(
                list: "review", author: "other", checks: "passing", review: "required", merge: "clean",
                jaiReview: "commented", jaiReviewedAt: "2026-01-01T12:30:00.500Z"
            )
        )
        #expect(row.latestReviewActivity.map { $0 == Date(timeIntervalSince1970: 1_767_270_600.5) } ?? false)
    }

    @MainActor @Test func aRefreshedListFindsTheViewersLatestReviewOrCachedPublishedComment() async throws {
        let date = "2026-01-01T12:30:00Z"
        let later = "2026-01-01T12:45:00Z"
        let row = PullRequestRow(
            repo: "acme/app", number: 7, title: "Fixture", head: "head", revision: "revision",
            diff: .ready, detail: "detail",
            status: .init(
                list: "review", author: "other", checks: "passing", review: "required", merge: "clean",
                jaiReview: "changes_requested", jaiReviewedAt: date
            )
        )
        var storage = PRKitStorage.inMemory()
        storage.mirror = ReviewFileStore(file: row.detailFileName)
        let client = PRViewerClient(access: .offline, transport: UnexpectedTransport())
        let model = PRsModel(client: client, storage: storage, network: PRNetwork(isOnline: true))
        model.featureSource = { PRKitConfiguration(features: [], orgDefault: .everyOwner, login: Self.viewer) }
        let ref = PullRequestRef(repo: "ACME/app", number: 7)
        let missing = PullRequestRef(repo: "acme/app", number: 8)
        let reviewed = try Date(date, strategy: .iso8601)
        #expect(await model.latestReviewActivity(for: [ref, missing], in: [row]) == [ref: reviewed])
        try storage.mirror.write(detailData(comments: comment(Self.viewer, at: later)), to: row.detailFileName)
        let commented = try Date(later, strategy: .iso8601)
        #expect(await model.latestReviewActivity(for: [ref, missing], in: [row]) == [ref: commented])
    }
}
