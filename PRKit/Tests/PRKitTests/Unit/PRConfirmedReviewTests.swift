import Foundation
@testable import PRKit
import PRKitTestSupport
import Testing

/// A review submit that asks the Worker to answer once GitHub has it (jai/prhub#234): which writes ask, both answers a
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

    @Test func issue234OnlyReviewSubmitsWithNothingToShowAskForAConfirmedAnswer() throws {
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

    @Test func issue234TheOutboxAsksForTheSameAnswerOnEveryTry() async throws {
        let access = PRViewerAccess(baseURL: { URL(string: "https://worker.test") }, bearer: { "fixture" }, discard: {})
        let client = PRViewerClient(access: access, transport: UnexpectedTransport())
        var fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(approve)) as? [String: Any])
        fields["client_ref"] = "job-234"
        let saved = try JSONSerialization.data(withJSONObject: fields)
        let answer = { (path: String, body: Data) in
            try await client.outboxRequest(path: path, body: body).value(forHTTPHeaderField: PRViewerClient.answerHeader)
        }
        #expect(try await answer("prs/acme/api/7/write", saved) == "confirmed")
        #expect(try await answer("prs/acme/api/7/write", JSONEncoder().encode(PRWrite.comment(body: "x"))) == nil)
        #expect(try await answer("prs/acme/api/7/ask", saved) == nil)
    }

    @Test func issue234EitherAnswerAWorkerGivesIsAWriteOutcome() throws {
        guard case .confirmed = try PRWriteOutcome.answered(Self.confirmed, askedForConfirmation: true) else {
            Issue.record("a confirmed answer")
            return
        }
        // An older Worker, or one that ignores the header, answers the detail.
        guard case .posted = try PRWriteOutcome.answered(Self.detail, askedForConfirmation: true) else {
            Issue.record("the detail answer")
            return
        }
        #expect(throws: (any Error).self) {
            try PRWriteOutcome.answered(Data(#"{"confirmed":false}"#.utf8), askedForConfirmation: true)
        }
        // A write that did not ask is decoded as a detail, as before: the short answer is not looked for.
        #expect(throws: (any Error).self) { try PRWriteOutcome.answered(Self.confirmed, askedForConfirmation: false) }
        // The write asks exactly when its body asks the Worker (`answersOnConfirmation`).
        let draft = PRDraftComment(id: UUID(), path: "a", line: 1, side: .right, body: "x")
        for write: PRWrite in [
            .pendingSubmit(.approve, body: ""), .review(.approve, body: "", commit: "h", comments: []),
            .review(.comment, body: "x", commit: "h", comments: [draft]), .comment(body: "x"), .pendingDiscard,
        ] {
            let body = try JSONEncoder().encode(write)
            #expect(write.asksForConfirmation == PRViewerClient.answersOnConfirmation(body), "\(write)")
        }
    }

    @Test func issue234AConfirmedReviewSaysApprovedAtOnceWithNoDetail() async throws {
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

    // MARK: - The follow, on the model

    /// Follow syncs, as the model reports them.
    private func followReads(of model: PRsModel) -> () -> Int {
        var reads = 0
        model.onEvent = { event in
            if case .synced(.reviewFollow, _) = event {
                reads += 1
            }
        }
        return { reads }
    }

    @Test func issue234AFollowEndsAtOnceWhenTheStoredCopyHasTheReview() async {
        let (kit, _) = kit()
        kit.model.rows = [row(detail: "with-review")]
        #expect(await kit.model.followConfirmedReview(ref) { $0.detail == "with-review" })
    }

    /// Only a copy with the review ends it, not any move of the row: a check run can store a new version first. A row
    /// a sync moved while the follow waited is looked at before the list is read again.
    @Test func issue234AFollowWaitsPastAVersionWithoutTheReviewAndReadsNothingASyncBrought() async throws {
        let (kit, _) = kit()
        let reads = followReads(of: kit.model)
        kit.model.rows = [row(detail: "before")]
        var asked: [String] = []
        let follow = Task {
            await kit.model.followConfirmedReview(ref) { row in
                asked.append(row.detail)
                return row.detail == "with-review"
            }
        }
        let clock = clock
        try await settle("the follow waits") { clock.sleepers == 1 }
        kit.model.rows = [row(detail: "checks-ran")]
        clock.advance(by: PRsModel.followGap)
        try await settle("the follow waits again") { asked.count == 2 && clock.sleepers == 1 }
        kit.model.rows = [row(detail: "with-review")]
        clock.advance(by: PRsModel.followGap)
        #expect(await follow.value)
        #expect(asked == ["before", "checks-ran", "with-review"])
        #expect(reads() == 0, "each version came with a sync of its own")
    }

    @Test func issue234AFollowGivesUpQuietlyAfterItsReads() async throws {
        let (kit, _) = kit()
        let reads = followReads(of: kit.model)
        kit.model.rows = [row(detail: "before")]
        let follow = Task { await kit.model.followConfirmedReview(ref) { _ in false } }
        for _ in 0 ..< PRsModel.followReads {
            try await clock.advance(by: PRsModel.followGap, afterSleepers: 1)
        }
        #expect(await follow.value == false)
        #expect(reads() == PRsModel.followReads)
        #expect(kit.model.rows.first?.detail == "before")
    }

    @Test func issue234ACancelledFollowReadsNoMore() async throws {
        let (kit, _) = kit()
        let reads = followReads(of: kit.model)
        kit.model.rows = [row(detail: "before")]
        let follow = Task { await kit.model.followConfirmedReview(ref) { _ in false } }
        let clock = clock
        try await settle("the follow waits") { clock.sleepers == 1 }
        follow.cancel()
        #expect(await follow.value == false)
        clock.advance(by: PRsModel.followGap * PRsModel.followReads)
        #expect(reads() == 0)
    }

    @Test func issue234ARepoInAnotherCaseIsTheSamePR() {
        let (kit, _) = kit()
        kit.model.rows = [row(detail: "before")]
        let shouted = PullRequestRef(repo: ref.repo.uppercased(), number: ref.number)
        #expect(kit.model.listedRow(shouted)?.detail == "before")
    }

    /// A newer review's follow takes the PR's place, and an older review's never does: the newer one's copy holds both.
    @Test func issue234ANewerReviewsFollowReplacesAnOlderOneButNeverTheReverse() async throws {
        let follows = PRReviewFollows()
        let older = Date(timeIntervalSince1970: 1000)
        let newer = older.addingTimeInterval(3)
        var ended = false
        #expect(follows.start(ref, submittedAt: older) {
            while !Task.isCancelled {
                await Task.yield()
            }
            ended = true
        })
        #expect(follows.start(ref, submittedAt: newer) {
            while !Task.isCancelled {
                await Task.yield()
            }
        })
        try await settle("the older one ended") { ended }
        #expect(!follows.start(ref, submittedAt: older) {}, "an older review's confirm, late")
        #expect(follows.isFollowing(ref), "the newer one still runs")
    }

    /// However often the row moves, a follow whose review never shows stops at its deadline.
    @Test func issue234AFollowStopsAtItsDeadlineWhileTheRowKeepsMoving() async throws {
        let (kit, _) = kit()
        let reads = followReads(of: kit.model)
        kit.model.rows = [row(detail: "v0")]
        var done = false
        let follow = Task {
            let found = await kit.model.followConfirmedReview(ref) { _ in false }
            done = true
            return found
        }
        let clock = clock
        var moves = 0
        while !done, moves < 30 {
            try await settle("the follow waits or ends") { done || clock.sleepers == 1 }
            guard !done else {
                break
            }
            moves += 1
            kit.model.rows = [row(detail: "v\(moves)")]
            clock.advance(by: PRsModel.followGap)
        }
        #expect(done, "stopped at the deadline, not after \(moves) moves")
        follow.cancel()
        #expect(await follow.value == false)
        #expect(moves <= Int(PRsModel.followDeadline / PRsModel.followGap))
        #expect(reads() == 0)
    }

    // MARK: - The whole way, on a sample PR

    /// A sample PR that answers as the Worker does (`PRSampleSet.readBackDelay`), over a detail with `pendingReview`
    /// when `pending` holds GitHub's pending comments. Any request fails the test: nothing is read live, or at all.
    private func sampleSession(
        readBack: Duration, pending: [String]? = nil
    ) throws -> (PRsModel, PRSession, reads: () -> Int) {
        let row = PullRequestRow(
            repo: ref.repo, number: ref.number, title: "Review", head: "h", revision: "sample", diff: .ready,
            detail: "sample", status: nil
        )
        var detail = PRTestPayload.detail(id: "PR_1")
        if let pending {
            let review = #"{"id":"PRR_1","body":"","comments":[\#(pending.joined(separator: ","))]}"#
            detail = detail.replacing(#""title":null}"#, with: #""title":null,"pendingReview":\#(review)}"#)
        }
        var samples = PRSampleSet(
            samples: [.init(row: row, detail: detail, diff: "", keyLines: nil)],
            mergedReviewed: [], mergedMine: [], answersOnPhone: true
        )
        samples.reviewDelay = .zero
        samples.readBackDelay = readBack
        let client = PRViewerClient(access: .offline, transport: UnexpectedTransport())
        let model = PRsModel(client: client, samples: samples, storage: .inMemory(), network: PRNetwork(isOnline: true))
        let clock = clock
        model.sleep = { try await clock.sleep(for: $0) }
        model.now = { clock.now }
        let reads = followReads(of: model)
        return try (model, model.session(for: #require(model.rows.first)), reads)
    }

    /// Moves the test clock on a gap at a time until `condition` holds, giving way to the follow between.
    private func advance(until condition: () -> Bool) async -> Bool {
        for _ in 0 ... PRsModel.followReads {
            for _ in 0 ..< 2000 where !condition() {
                await Task.yield()
            }
            guard !condition() else {
                return true
            }
            clock.advance(by: PRsModel.followGap)
        }
        return condition()
    }

    @Test func issue234AnOpenPRShowsTheReviewWhenTheReadBackStoresItWithNoReopen() async throws {
        let (model, session, _) = try sampleSession(readBack: .zero)
        session.descriptionAppeared()
        let reviews = { session.content?.detail.reviews.nodes.count ?? -1 }
        let before = reviews()
        try session.submitReview("", to: .review(.approve))
        try await settle("Approved") { model.reviewToast?.phase == .done }
        #expect(await advance { reviews() == before + 1 }, "the review, with the PR still open")
        #expect(session.content?.detail.reviews.nodes.last?.state == "APPROVED")
    }

    /// GitHub has the pending review: its comments are posted, so none shows as pending, nor invites a second review,
    /// while the Worker reads the PR back.
    @Test func issue234AConfirmedPendingReviewLeavesNothingPending() async throws {
        let comment = """
        {"id":"PRRC_1","path":"src/a.ts","line":12,"side":"RIGHT","body":"GitHub's","createdAt":"2026-11-20T10:00:00Z",
        "outdated":false,"thread":null,"file":false}
        """
        let (model, session, _) = try sampleSession(readBack: .seconds(3600), pending: [comment])
        #expect(session.usesPendingReview && session.pendingGoing == 1)
        try session.submitReview("", to: .review(.approve))
        var pendingAtDone: Int?
        try await settle("Approved") {
            if model.reviewToast?.phase == .done, pendingAtDone == nil {
                pendingAtDone = session.pending.count
            }
            return pendingAtDone != nil
        }
        #expect(pendingAtDone == 0, "nothing pending once GitHub has it")
        #expect(session.pendingGoing == 0)
        // Opened again before the read-back, on the copy from before the submit: its pending review is the submitted one.
        let row = try #require(model.rows.first)
        #expect(row.detail == "sample", "the row has not moved")
        let reopened = model.session(for: row)
        #expect(reopened.pending.isEmpty, "nothing pending again on the copy from before")
        #expect(reopened.pendingGoing == 0)
    }

    /// A disconnect ends every follow, and no screen from before hears one.
    @Test func issue234ADisconnectEndsTheFollows() async throws {
        let (model, session, reads) = try sampleSession(readBack: .seconds(3600))
        session.descriptionAppeared()
        try session.submitReview("", to: .review(.approve))
        try await settle("Approved") { model.reviewToast?.phase == .done }
        #expect(model.reviewControl.follows.isFollowing(ref))
        model.reviewControl.reset()
        #expect(!model.reviewControl.follows.isFollowing(ref))
        #expect(model.reviewControl.follows.sessions(on: ref).isEmpty)
        _ = await advance { false }
        #expect(reads() == 0, "no read after the disconnect")
    }

    /// The screen left at once, before the Worker's read-back: the model still follows the row, so the copy on the phone
    /// comes to have the review, and the PR opened again shows nothing pending.
    @Test func issue234AReviewConfirmedAfterTheScreenLeftStillReachesThePhonesCopy() async throws {
        let comment = """
        {"id":"PRRC_1","path":"src/a.ts","line":12,"side":"RIGHT","body":"GitHub's","createdAt":"2026-11-20T10:00:00Z",
        "outdated":false,"thread":null,"file":false}
        """
        let (model, session, reads) = try sampleSession(readBack: .seconds(3), pending: [comment])
        try session.submitReview("", to: .review(.approve))
        try await settle("Approved") { model.reviewToast?.phase == .done }
        #expect(await advance { !model.reviewControl.follows.isFollowing(ref) }, "the follow found it")
        #expect(reads() >= 1, "the list was read with no screen")
        let row = try #require(model.rows.first)
        #expect(row.detail != "sample", "the row at the read-back's version")
        let reopened = model.session(for: row)
        #expect(reopened.pending.isEmpty, "nothing pending on the PR opened again")
        #expect(reopened.content?.detail.reviews.nodes.last?.state == "APPROVED")
    }

    /// A pending review's answer that comes through the outbox after the toast stopped waiting: nothing pending either.
    @Test func issue234ALateOutboxConfirmOfAPendingReviewLeavesNothingPending() async throws {
        let (kit, host) = kit()
        kit.model.rows = [row(detail: "before")]
        let comment = """
        {"id":"PRRC_1","path":"src/a.ts","line":12,"side":"RIGHT","body":"GitHub's","createdAt":"2026-11-20T10:00:00Z",
        "outdated":false,"thread":null,"file":false}
        """
        let review = #"{"id":"PRR_1","body":"","comments":[\#(comment)]}"#
        let json = PRTestPayload.detail(id: "PR_1")
            .replacing(#""title":null}"#, with: #""title":null,"pendingReview":\#(review)}"#)
        let pending = try PullRequestDetail.decode(Data(json.utf8))
        kit.model.pendingSync.note(pending, for: ref)
        #expect(kit.model.pendingSync.comments(for: ref).count == 1)
        let submit = PRWrite.pendingSubmit(.approve, body: "")
        let sent = kit.model.submitReview(submit, to: ref, drafts: [], head: "h", answer: "approved") { _, _ in }
        try await settle("the submit queued") { host.held.jobs.count == 1 }
        try await clock.advance(by: kit.model.answerWait, afterSleepers: 1)
        await sent.value
        kit.outboxAnswered(id: host.held.jobs[0].id, data: Self.confirmed)
        #expect(kit.model.pendingSync.comments(for: ref).isEmpty)
    }
}
