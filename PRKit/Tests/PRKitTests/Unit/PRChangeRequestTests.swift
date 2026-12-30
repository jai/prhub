import Foundation
@testable import PRKit
import PRKitCore
import PRKitTestSupport
import Synchronization
import Testing

/// Decoding, row resolution, and session lifecycle for re-requested change-request AI checks.
@MainActor
struct PRChangeRequestTests {
    private static let head = "504754b2bc3ce5db892dde980e4bc83b60ff7a68"
    private static let checkKey = "0000000000000001"
    private static let requestedAt = "2026-11-06T05:00:00Z"
    private static let reRequestedAt = "2026-11-06T08:00:00Z"
    private static let checkedAt = "2026-11-06T08:02:00Z"

    @Test func unknownFutureEnumValuesDecodeResiliently() throws {
        let json = """
        {"verdict":"partial","summary":"Some items remain open.",
         "items":[{"point":"Add test","status":"deferred","note":"Tracked in follow-up."}],
         "checkedAt":"\(Self.checkedAt)","head":"\(Self.head)","checkKey":"\(Self.checkKey)"}
        """
        let check = try JSONDecoder().decode(PRChangeRequestCheck.self, from: Data(json.utf8))
        #expect(check.verdict == .unclear)
        #expect(check.items.first?.status == .unclear)

        let summaryJson = #"{"status":"queued"}"#
        let summary = try JSONDecoder().decode(PRChangeRequestCheckSummary.self, from: Data(summaryJson.utf8))
        #expect(summary.status == .failed)
    }

    @Test func cachedVerdictFollowsThePointsOnTheCardAndInTheRow() throws {
        let json = """
        {"verdict":"addressed","summary":"All requested changes were addressed.",
         "items":[{"point":"Cap retries","status":"fixed","note":"Added a cap."},
                  {"point":"Test exhaustion","status":"open","note":"No test."}],
         "checkedAt":"\(Self.checkedAt)","head":"\(Self.head)","checkKey":"\(Self.checkKey)"}
        """
        let check = try JSONDecoder().decode(PRChangeRequestCheck.self, from: Data(json.utf8))
        #expect(check.verdict.label == "Partly fixed")
        #expect(check.summary == "Some requested changes were addressed.")
        #expect(check.summaryRow.verdict == check.verdict)

        let stale = json.replacingOccurrences(
            of: "All requested changes were addressed.",
            with: "  Could not determine whether the requested changes were addressed.  "
        )
        let offline = try JSONDecoder().decode(PRChangeRequestCheck.self, from: Data(stale.utf8))
        #expect(offline.summary == check.summary)
    }

    @Test func cardPresentsTheReviewTimelineInOrderAndOmitsAnAbsentRequest() {
        let info = PRChangeRequestInfo(
            requestedAt: Self.requestedAt, reRequested: true, reRequestedAt: Self.reRequestedAt
        )
        let card = PRChangeRequestCard(info: info, checkState: .checking, offersCheck: true, onRecheck: {})
        #expect(card.timeline.map(\.title) == ["You requested changes", "Review requested again"])
        #expect(card.timeline.map(\.date) == [info.requestedDate, info.reRequestedDate])

        let waiting = PRChangeRequestCard(
            info: .init(requestedAt: Self.requestedAt, reRequested: false, reRequestedAt: Self.reRequestedAt),
            checkState: .idle, offersCheck: true, onRecheck: {}
        )
        #expect(waiting.timeline.map(\.title) == ["You requested changes"])
        #expect(waiting.bar == nil)
    }

    @Test func cardShowsTheCheckStateAndCountsOnlyFixedPoints() {
        let info = PRChangeRequestInfo(requestedAt: Self.requestedAt, reRequested: true)
        func card(_ state: PRChangeRequestCheckState) -> PRChangeRequestCard {
            PRChangeRequestCard(info: info, checkState: state, offersCheck: true, onRecheck: {})
        }
        let cases: [([PRChangeRequestCheck.ItemStatus], String, String)] = [
            ([.fixed, .fixed], "Changes addressed", "2 of 2 fixed"),
            ([.fixed, .replied], "Partly fixed", "1 of 2 fixed"),
            ([.open, .replied], "Not addressed", "0 of 2 fixed"),
            ([.unclear, .unclear], "Could not determine", "0 of 2 fixed"),
            ([.unclear, .open], "Not addressed", "0 of 2 fixed"),
            ([.unclear, .replied], "Not addressed", "0 of 2 fixed"),
        ]
        for (statuses, title, count) in cases {
            let check = PRChangeRequestCheck(
                summary: "Updates", items: statuses.map {
                    .init(point: "Test", status: $0, note: "")
                }, checkedAt: Self.checkedAt, head: Self.head, checkKey: Self.checkKey
            )
            let ready = card(.ready(check))
            #expect(ready.bar?.title == title)
            #expect(ready.bar?.date == check.checkedDate)
            #expect(ready.fixedCount == count)
        }
        #expect(card(.checking).bar?.title == "Check pending")
        #expect(card(.checking).fixedCount == nil)
        #expect(card(.failed("Timed out")).bar?.title == "Check failed")
        #expect(card(.failed("Timed out")).fixedCount == nil)
    }

    @Test func resolvedChangeRequestFallsBackOnOlderWorkersAndHidesWhenUnblocked() {
        let status = PullRequestStatus(
            repo: "acme/app", number: 7, url: "https://github.com/acme/app/pull/7",
            title: "Retry upload", state: .open, checks: .passing, merge: .blocked, review: .changesRequested
        )
        let reviewedAt = Date(timeIntervalSince1970: 1_793_941_200)
        let legacy = PRListPullRequest(
            status: status, jaiReview: .changesRequested, jaiReviewedAt: reviewedAt, jaiReviewRequested: true,
            found: true
        )
        let fallback = legacy.resolvedChangeRequest
        #expect(fallback?.reRequested == true)
        #expect(fallback?.requestedDate == reviewedAt)
        #expect(fallback?.check == nil)

        let approved = PRListPullRequest(status: status, jaiReview: .approved, jaiReviewedAt: reviewedAt, found: true)
        #expect(approved.resolvedChangeRequest == nil)

        let mergedStatus = PullRequestStatus(
            repo: "acme/app", number: 7, url: "https://github.com/acme/app/pull/7",
            title: "Retry upload", state: .merged
        )
        let merged = PRListPullRequest(status: mergedStatus, jaiReview: .changesRequested, found: true)
        #expect(merged.resolvedChangeRequest == nil)
    }

    @Test func rowCheckFileNameExistsOnlyWhenReady() {
        let baseInfo = PRChangeRequestInfo(
            requestedAt: Self.requestedAt, reRequested: true, reRequestedAt: Self.reRequestedAt,
            checkKey: Self.checkKey, check: .init(status: .checking)
        )
        let checkingRow = makeRow(changeRequest: baseInfo)
        #expect(checkingRow.changeRequestCheckFileName == nil)

        let readyRow = makeRow(changeRequest: baseInfo.with(check: .init(
            status: .ready, verdict: .addressed, summary: "Fixed", checkedAt: Self.checkedAt
        )))
        #expect(readyRow.changeRequestCheckFileName == "acme__app__7__\(Self.head)__change-request-v1-\(Self.checkKey).json")
    }

    @Test(arguments: [
        (PRChangeRequestVerdict.addressed, "Changes addressed"),
        (.partlyFixed, "Partly fixed"),
        (.notAddressed, "Not addressed"),
        (.unclear, "Could not determine"),
    ])
    func sessionLoadsAndCachesVerdictAndUpdatesRowInPlace(
        verdict: PRChangeRequestVerdict, expectedLabel: String
    ) async throws {
        let requests = Mutex<[URL]>([])
        let items = switch verdict {
        case .addressed: #"[{"point":"Cap retries","status":"fixed","note":"Added retry cap."}]"#
        case .partlyFixed: #"[{"point":"Cap retries","status":"fixed","note":"Added cap."},{"point":"Test","status":"open","note":""}]"#
        case .notAddressed: #"[{"point":"Cap retries","status":"open","note":"Missing cap."}]"#
        case .unclear: "[]"
        }
        let payload = """
        {"verdict":"\(verdict.rawValue)","summary":"Summary for \(verdict.rawValue).",
         "items":\(items),
         "checkedAt":"\(Self.checkedAt)","head":"\(Self.head)","checkKey":"\(Self.checkKey)",
         "requestedChangesAt":"\(Self.requestedAt)","reRequestedAt":"\(Self.reRequestedAt)"}
        """
        let access = PRViewerAccess(baseURL: { URL(string: "https://worker.test")! }, bearer: { "t" }, discard: {})
        let client = PRViewerClient(access: access) { request in
            let url = try #require(request.url)
            requests.withLock { $0.append(url) }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(payload.utf8), response)
        }
        let info = PRChangeRequestInfo(
            requestedAt: Self.requestedAt, reRequested: true, reRequestedAt: Self.reRequestedAt,
            checkKey: Self.checkKey, check: .init(status: .checking)
        )
        let model = PRsModel(client: client, storage: .inMemory(), network: PRNetwork(isOnline: true))
        model.rows = [makeRow(changeRequest: info)]
        let detail = try PullRequestDetail.decode(Data(PRTestPayload.detail(head: Self.head, title: "Retry").utf8))
        let session = PRSession(
            ref: PullRequestRef(repo: "acme/app", number: 7), title: "Retry",
            content: PRContent(detail: detail, document: nil), changeRequestInfo: info, tappedAt: 0, model: model
        )

        await session.loadChangeRequestCheckIfNeeded()
        guard case let .ready(loaded) = session.changeRequestCheck else {
            Issue.record("Expected ready state, got \(session.changeRequestCheck)")
            return
        }
        #expect(loaded.verdict == verdict)
        #expect(loaded.verdict.label == expectedLabel)
        #expect(model.rows.first?.status?.changeRequest?.check?.verdict == verdict)
        #expect(requests.withLock(\.count) == 1)

        // Calling again uses the cached answer without hitting the Worker.
        await session.loadChangeRequestCheckIfNeeded()
        #expect(requests.withLock(\.count) == 1)

        // Explicit Recheck sends retry=1.
        await session.loadChangeRequestCheck(retry: true)
        let lastQuery = requests.withLock { $0.last?.query ?? "" }
        #expect(requests.withLock(\.count) == 2)
        #expect(lastQuery.contains("retry=1"))
    }

    @Test func sessionShowsStoredTimeoutFailureWithoutAutoRetryingUntilRecheck() async throws {
        let requests = Mutex<Int>(0)
        let access = PRViewerAccess(baseURL: { URL(string: "https://worker.test")! }, bearer: { "t" }, discard: {})
        let client = PRViewerClient(access: access) { request in
            requests.withLock { $0 += 1 }
            let url = try #require(request.url)
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(#"{"error":"Model unavailable."}"#.utf8), response)
        }
        let info = PRChangeRequestInfo(
            requestedAt: Self.requestedAt, reRequested: true, reRequestedAt: Self.reRequestedAt,
            checkKey: Self.checkKey, check: .init(status: .failed, error: "The check timed out.")
        )
        let model = PRsModel(client: client, storage: .inMemory(), network: PRNetwork(isOnline: true))
        model.rows = [makeRow(changeRequest: info)]
        let detail = try PullRequestDetail.decode(Data(PRTestPayload.detail(head: Self.head, title: "Retry").utf8))
        let session = PRSession(
            ref: PullRequestRef(repo: "acme/app", number: 7), title: "Retry",
            content: PRContent(detail: detail, document: nil), changeRequestInfo: info, tappedAt: 0, model: model
        )

        await session.loadChangeRequestCheckIfNeeded()
        #expect(session.changeRequestCheck == .failed("The check timed out."))
        #expect(requests.withLock { $0 } == 0)

        await session.loadChangeRequestCheck(retry: true)
        #expect(session.changeRequestCheck == .failed("Model unavailable."))
        #expect(requests.withLock { $0 } == 1)
    }

    private func makeRow(changeRequest: PRChangeRequestInfo) -> PullRequestRow {
        PullRequestRow(
            repo: "acme/app", number: 7, title: "Retry upload", head: Self.head, revision: "\(Self.head)-main",
            diff: .ready, detail: "v1",
            status: .init(
                list: "review", author: "alex", checks: "passing", review: "changes_requested", merge: "blocked",
                jaiReview: "changes_requested", jaiReviewedAt: Self.requestedAt, requestedAt: Self.reRequestedAt,
                changeRequest: changeRequest
            )
        )
    }
}
