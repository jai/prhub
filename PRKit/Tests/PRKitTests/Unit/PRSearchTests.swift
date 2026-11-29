import Foundation
@testable import PRKit
import PRKitCore
import Testing

@MainActor
struct PRSearchTests {
    @Test func searchRoutesMapToSearchRequestArea() {
        #expect(PRRequestArea(path: "prs/search") == .search)
        #expect(PRRequestArea(path: "prs/search/sync") == .search)
        #expect(PRRequestArea.search.isPullRequest == false)
    }

    @Test func clientBuildsSearchQueryAndDecodesResponse() async throws {
        final class Capture: @unchecked Sendable {
            var request: URLRequest?
        }
        let capture = Capture()
        let json = """
        {
          "items": [
            {
              "repo": "acme/web",
              "number": 412,
              "title": "Add retry backoff for checkout",
              "state": "merged",
              "author": "octocat",
              "updated_at": "2026-11-29T05:00:00Z"
            }
          ],
          "indexed_count": 42,
          "backfilled_at": 1764392400000,
          "syncing": false,
          "rate_limited_until": null
        }
        """
        let access = PRViewerAccess(
            baseURL: { URL(string: "https://worker.example") },
            bearer: { "tok" },
            discard: {}
        )
        let client = PRViewerClient(access: access) { request in
            capture.request = request
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil
            )!
            return (Data(json.utf8), response)
        }

        let answer = try await client.searchPullRequests(
            query: "checkout", state: .merged, repo: "acme/web", limit: 25
        )
        #expect(answer.indexedCount == 42)
        #expect(answer.items.count == 1)
        #expect(answer.items[0].ref == PullRequestRef(repo: "acme/web", number: 412))
        #expect(answer.items[0].state == .merged)

        let url = try #require(capture.request?.url)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let map = Dictionary(uniqueKeysWithValues: items.compactMap { item in item.value.map { (item.name, $0) } })
        #expect(url.path == "/prs/search")
        #expect(map["q"] == "checkout")
        #expect(map["state"] == "merged")
        #expect(map["repo"] == "acme/web")
        #expect(map["limit"] == "25")
    }

    @Test func sampleSearchFiltersByKeywordStateAndNumber() async {
        let openRow = PullRequestRow(
            repo: "acme/web", number: 412, title: "Add checkout retry", head: "a", revision: "1",
            diff: .ready, detail: "1", status: PullRequestRow.Status(
                list: "review", author: "octocat", checks: "passing", review: "required", merge: "clean",
                jaiReview: nil, jaiReviewedAt: nil
            )
        )
        let mergedRow = PullRequestRow(
            repo: "acme/api", number: 88, title: "Fix webhook signature check", head: "b", revision: "1",
            diff: .ready, detail: "1", status: PullRequestRow.Status(
                list: "merged", author: "mona", checks: "passing", review: "approved", merge: "clean",
                jaiReview: nil, jaiReviewedAt: nil, mergedAt: "2026-11-28T10:00:00Z"
            )
        )
        let samples = PRSampleSet(
            samples: [.init(row: openRow, detail: "{}", diff: "", keyLines: nil)],
            mergedReviewed: [mergedRow],
            mergedMine: [],
            answersOnPhone: true
        )
        let client = PRViewerClient(access: PRViewerAccess(baseURL: { nil }, bearer: { "" }, discard: {})) { _ in
            throw URLError(.badURL)
        }
        let model = PRSearchModel(client: client, samples: samples, debounceDuration: .zero)

        await model.loadIfNeeded()
        #expect(model.indexedCount == 2)
        #expect(model.items.count == 2)

        model.filter = .merged
        await model.searchNow()
        #expect(model.items.map(\.number) == [88])

        model.filter = .all
        model.query = "#412"
        await model.searchNow()
        #expect(model.items.map(\.number) == [412])

        model.query = "webhook mona"
        await model.searchNow()
        #expect(model.items.map(\.number) == [88])
    }
}
