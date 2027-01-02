import Foundation
@testable import PRKit
import PRKitTestSupport
import Testing

/// A review submit that asks the Worker to answer once GitHub has it (jai/prhub#109): which writes ask, both answers a
/// Worker can give, Approved at GitHub's yes, and an open PR following its row to the new detail with no live read.
@MainActor
struct PRConfirmedReviewTests {
    private typealias Host = PROutboxJobTests.Host
    private let ref = PullRequestRef(repo: "acme/confirmed-\(UUID().uuidString.prefix(8))", number: 7)
    private let approve = PRWrite.review(.approve, body: "", commit: "c", comments: [])
    private let clock = TestClock()
    private static let confirmed = Data(#"{"confirmed":true}"#.utf8)
    private static let detail = Data("""
    {"url":"u","head":"h","base":"main","headBranch":"b","author":null,"isAuthor":false,"body":"","additions":0,
    "deletions":0,"changedFiles":0,"reviewDecision":null,"mergeState":"CLEAN","labels":[],"checks":[],
    "comments":{"nodes":[]},"reviews":{"nodes":[]},"reviewThreads":{"nodes":[]},"title":null}
    """.utf8)

    private func kit() -> (PRKitController, Host) {
        let host = Host()
        let kit = PRKitController(host: host, storage: .inMemory(), network: PRNetwork(isOnline: true))
        kit.model.answerWait = .seconds(15)
        let clock = clock
        kit.model.sleep = { try await clock.sleep(for: $0) }
        kit.model.now = { clock.now }
        kit.model.isOnline = { true }
        return (kit, host)
    }

    private func row(detail: String) -> PullRequestRow {
        PullRequestRow(
            repo: ref.repo, number: ref.number, title: "Review", head: "h", revision: "a", diff: .ready,
            detail: detail, status: .init(
                list: "review", author: "octocat", checks: "passing", review: "pending", merge: "clean",
                jaiReview: nil, jaiReviewedAt: nil
            )
        )
    }

    @Test func issue109OnlyReviewSubmitsWithNothingToShowAskForAConfirmedAnswer() throws {
        let asks = { (write: PRWrite) in try PRViewerClient.answersOnConfirmation(JSONEncoder().encode(write)) }
        let line = PRDraftComment(id: UUID(), path: "a.swift", line: 3, side: .right, body: "private")
        #expect(try asks(approve))
        #expect(try asks(.review(.requestChanges, body: "why", commit: "c", comments: [])))
        #expect(try asks(.pendingSubmit(.approve, body: "")))
        // Their screens show what they sent from the detail that comes back.
        #expect(try !asks(.review(.approve, body: "", commit: "c", comments: [line])))
        #expect(try !asks(.comment(body: "x")))
        #expect(try !asks(.pendingAdd(pullRequest: "p", path: "a.swift", line: 3, side: .right, body: "x")))
        #expect(try !asks(.labelAdd(name: "bug")))
        #expect(!PRViewerClient.answersOnConfirmation(Data("not json".utf8)))
    }

    @Test func issue109TheOutboxAsksForTheSameAnswerOnEveryTry() async throws {
        let access = PRViewerAccess(baseURL: { URL(string: "https://worker.test") }, bearer: { "fixture" }, discard: {})
        let client = PRViewerClient(access: access, transport: UnexpectedTransport())
        var fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(approve)) as? [String: Any])
        fields["client_ref"] = "job-109"
        let saved = try JSONSerialization.data(withJSONObject: fields)
        let answer = { (path: String, body: Data) in
            try await client.outboxRequest(path: path, body: body).value(forHTTPHeaderField: PRViewerClient.answerHeader)
        }
        #expect(try await answer("prs/acme/api/7/write", saved) == "confirmed")
        #expect(try await answer("prs/acme/api/7/write", JSONEncoder().encode(PRWrite.comment(body: "x"))) == nil)
        #expect(try await answer("prs/acme/api/7/ask", saved) == nil)
    }

    @Test func issue109EitherAnswerAWorkerGivesIsAWriteOutcome() throws {
        guard case .confirmed = try PRWriteOutcome.answered(Self.confirmed) else {
            Issue.record("a confirmed answer")
            return
        }
        // An older Worker, or one that ignores the header, answers the detail.
        guard case .posted = try PRWriteOutcome.answered(Self.detail) else {
            Issue.record("the detail answer")
            return
        }
        #expect(throws: (any Error).self) { try PRWriteOutcome.answered(Data(#"{"confirmed":false}"#.utf8)) }
    }

    @Test func issue109AConfirmedReviewSaysApprovedAtOnceWithNoDetail() async throws {
        let (kit, host) = kit()
        kit.model.rows = [row(detail: "before")]
        var settled: [(phase: PRReviewToast.Phase, hasDetail: Bool)] = []
        let sent = kit.model.submitReview(approve, to: ref, drafts: [], head: "h", answer: "approved") { phase, detail in
            settled.append((phase, detail != nil))
        }
        try await settle("review queued") { host.held.jobs.count == 1 }
        kit.outboxAnswered(id: host.held.jobs[0].id, data: Self.confirmed)
        await sent.value
        #expect(kit.model.reviewToast?.phase == .done)
        #expect(kit.model.reviewToast?.words == "Approved")
        #expect(kit.model.yourReview(on: ref) == .approved)
        #expect(settled.last?.phase == .done)
        #expect(settled.last?.hasDetail == false)
    }

    @Test func issue109AFollowEndsAtOnceWhenTheRowHasMovedAlready() async {
        let (kit, _) = kit()
        kit.model.rows = [row(detail: "after")]
        #expect(await kit.model.rowAfterConfirmedReview(ref, from: "before")?.detail == "after")
    }

    @Test func issue109AnOpenPRFollowsItsRowWhenTheReadBackMovesIt() async throws {
        let (kit, _) = kit()
        kit.model.rows = [row(detail: "before")]
        let follow = Task { await kit.model.rowAfterConfirmedReview(ref, from: "before") }
        let clock = clock
        try await settle("the follow waits") { clock.sleepers == 1 }
        // While it waits, the Worker's read-back stores the review and a sync brings the row.
        kit.model.rows = [row(detail: "after")]
        clock.advance(by: PRsModel.followGap)
        #expect(await follow.value?.detail == "after")
    }

    /// The whole way on a sample PR that answers as the Worker does (`PRSampleSet.readBackDelay`): the open screen
    /// shows the review once the row moves, from the copy saved on the phone, with no request at all.
    @Test func issue109AnOpenPRShowsTheReviewWhenItsRowMovesWithNoReopen() async throws {
        let row = PullRequestRow(
            repo: ref.repo, number: ref.number, title: "Review", head: "h", revision: "sample", diff: .ready,
            detail: "sample", status: nil
        )
        var samples = PRSampleSet(
            samples: [.init(row: row, detail: PRTestPayload.detail(), diff: "", keyLines: nil)],
            mergedReviewed: [], mergedMine: [], answersOnPhone: true
        )
        samples.reviewDelay = .zero
        samples.readBackDelay = .zero
        // Any request fails the test: the screen reads nothing live, or at all.
        let client = PRViewerClient(access: .offline, transport: UnexpectedTransport())
        let model = PRsModel(client: client, samples: samples, storage: .inMemory(), network: PRNetwork(isOnline: true))
        let clock = clock
        model.sleep = { try await clock.sleep(for: $0) }
        let session = try model.session(for: #require(model.rows.first))
        let reviews = { session.content?.detail.reviews.nodes.count ?? -1 }
        let before = reviews()
        try session.submitReview("", to: .review(.approve))
        try await settle("Approved") { model.reviewToast?.phase == .done }
        try await settle("the row moved") { model.rows.first?.detail != "sample" }
        for _ in 0 ..< 2 * PRsModel.followReads where reviews() == before {
            clock.advance(by: PRsModel.followGap)
            for _ in 0 ..< 1000 {
                await Task.yield()
            }
        }
        #expect(reviews() == before + 1, "the review, with the PR still open")
        #expect(session.content?.detail.reviews.nodes.last?.state == "APPROVED")
    }

    @Test func issue109AFollowGivesUpQuietlyAfterItsReads() async throws {
        let (kit, _) = kit()
        kit.model.rows = [row(detail: "before")]
        let follow = Task { await kit.model.rowAfterConfirmedReview(ref, from: "before") }
        for _ in 0 ..< PRsModel.followReads {
            try await clock.advance(by: PRsModel.followGap, afterSleepers: 1)
        }
        #expect(await follow.value == nil)
        #expect(kit.model.rows.first?.detail == "before")
    }
}
