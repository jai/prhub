import DurableNetworking
import Foundation
@testable import PRKit
import PRKitTestSupport
import SwiftUI
import Synchronization
import Testing

/// Interrupted review submissions and foreground-resume reconciliation: `PRReviewToast` wraps submission in a
/// background task, kicks held outbox jobs on foreground return, checks live PR detail when needed, and never leaves
/// `.sending` stuck indefinitely.
@MainActor
struct PRReviewToastRecoveryTests {
    private let ref = PullRequestRef(repo: "acme/toast-\(UUID().uuidString.prefix(8))", number: 7)
    private let approve = PRWrite.review(.approve, body: "", commit: "c", comments: [])
    private let clock = TestClock()
    private nonisolated static let submittedWall = Date(timeIntervalSince1970: 1_700_000_100)
    private nonisolated static let detail = Data("""
    {"url":"u","head":"h","base":"main","headBranch":"b","author":null,"isAuthor":false,"body":"","additions":0,
    "deletions":0,"changedFiles":0,"reviewDecision":null,"mergeState":"CLEAN","labels":[],"checks":[],
    "comments":{"nodes":[]},"reviews":{"nodes":[]},"reviewThreads":{"nodes":[]},"title":null}
    """.utf8)

    private func submit(
        _ kit: PRKitController, _ write: PRWrite, drafts: [PRDraftComment] = [],
        settled: @escaping @MainActor (PRReviewToast.Phase) -> Void = { _ in }
    ) -> Task<Void, Never> {
        kit.model.submitReview(write, to: ref, drafts: drafts, head: "h", answer: "approved") { phase, _ in
            settled(phase)
        }
    }

    private func passTheWait(_ kit: PRKitController) async throws {
        try await clock.advance(by: kit.model.answerWait, afterSleepers: 1)
    }

    private func passTheDwell() async throws {
        try await clock.advance(by: ToastStyle.dwell, afterSleepers: 1)
    }

    @Test func backgroundTaskWrapsReviewSubmission() async throws {
        let outbox = ControlledOutbox()
        let kit = controlledKit(outbox: outbox, transport: UnexpectedTransport())
        var names: [String] = []
        kit.model.reviewControl.withBackgroundTask = { name, work in
            names.append(name)
            await work()
        }
        let sending = submit(kit, approve)
        try await settle("outbox registered a waiting review") { !kit.model.waiting.isEmpty }
        kit.outboxAnswered(id: outbox.jobs[0].id, data: Self.detail)
        await sending.value
        #expect(names == ["PRReviewSubmit"])
        #expect(kit.model.reviewToast?.phase == .done)
    }

    @Test func cancelledSubmissionNeverStaysStuckInSending() async throws {
        let outbox = ControlledOutbox()
        let kit = controlledKit(outbox: outbox, transport: UnexpectedTransport())
        let draft = PRDraftComment(id: UUID(), path: "a.swift", line: 4, side: .right, body: "Check null")
        let sending = submit(kit, .review(.approve, body: "", commit: "c", comments: [draft]), drafts: [draft])
        try await settle("outbox registered a waiting review") { !kit.model.waiting.isEmpty }
        sending.cancel()
        await sending.value
        guard case let .failed(reason) = kit.model.reviewToast?.phase else {
            Issue.record("expected failed phase after cancellation, got \(String(describing: kit.model.reviewToast?.phase))")
            return
        }
        #expect(!reason.contains("CancellationError"), "surfaces a human message, not a raw Swift error")
        #expect(kit.model.draftStore.load(ref) == [draft], "drafts are restored on interruption")

        let direct = directKit(transport: ScriptedTransport { _ in throw URLError(.cancelled) })
        let directSend = submit(direct, approve)
        await directSend.value
        if case .sending = direct.model.reviewToast?.phase {
            Issue.record("direct cancelled review must never remain stuck in .sending")
        }
        #expect(outbox.jobs.count == 1)
    }

    @Test func droppedConnectionReconcilesWhenReviewLandedOnServer() async {
        let landedJSON = Self.detailWithApproval(id: "R_landed", login: "octocat", at: "2023-11-14T22:15:02Z")
        let transport = ScriptedTransport { request in
            if request.httpMethod == "POST" {
                throw URLError(.networkConnectionLost)
            }
            return (landedJSON, Self.okResponse(for: request))
        }
        let kit = directKit(transport: transport, login: "octocat")
        let sending = submit(kit, approve)
        await sending.value
        #expect(kit.model.reviewToast?.phase == .done)
        #expect(kit.model.reviewToast?.words == "Approved")
    }

    @Test func issue213DisplacedDirectApprovalChecksGitHubAfterALostConnection() async throws {
        let landed = Self.detailWithApproval(id: "R_landed", login: "octocat", at: "2023-11-14T22:15:02Z")
        let response = AsyncStream<Void>.makeStream()
        let firstPath = "/prs/\(ref.repo)/\(ref.number)/write"
        let started = Mutex(false)
        let transport = ScriptedTransport { request in
            if request.url?.path == firstPath {
                started.withLock { $0 = true }
                for await _ in response.stream {}
                throw URLError(.networkConnectionLost)
            }
            return (landed, Self.okResponse(for: request))
        }
        let kit = directKit(transport: transport, login: "octocat")
        var confirmed: [PullRequestRef] = []
        kit.model.recordApproval = { step, ref in
            if step == .success {
                confirmed.append(ref)
            }
        }
        let first = submit(kit, approve)
        try await settle("first write in flight") { started.withLock { $0 } }
        let other = PullRequestRef(repo: ref.repo, number: 8)
        let second = kit.model.submitReview(approve, to: other, drafts: [], head: "h", answer: "approved") { _, _ in }
        await second.value
        response.continuation.finish()
        await first.value
        #expect(confirmed == [other, ref])
        #expect(kit.model.lateRefusal == nil)
    }

    @Test func issue213ForegroundRecoversADisplacedApprovalWhenItsAnswerWasLost() async throws {
        let outbox = ControlledOutbox()
        let landed = Self.detailWithApproval(id: "R_landed", login: "octocat", at: "2023-11-14T22:15:02Z")
        let firstPath = "/prs/\(ref.repo)/\(ref.number)/detail"
        let transport = ScriptedTransport { request in
            guard request.url?.path == firstPath else { throw URLError(.resourceUnavailable) }
            return (landed, Self.okResponse(for: request))
        }
        let kit = controlledKit(outbox: outbox, transport: transport, login: "octocat")
        var confirmed: [PullRequestRef] = []
        kit.model.recordApproval = { step, ref in
            if step == .success {
                confirmed.append(ref)
            }
        }
        let first = submit(kit, approve)
        try await passTheWait(kit)
        await first.value
        let other = PullRequestRef(repo: ref.repo, number: 8)
        let second = kit.model.submitReview(approve, to: other, drafts: [], head: "h", answer: "approved") { _, _ in }
        try await settle("second approval queued") { outbox.jobs.count == 2 }
        kit.outboxAnswered(id: outbox.jobs[1].id, data: Self.detail)
        await second.value
        kit.model.reviewScenePhaseChanged(.background)
        kit.model.reviewScenePhaseChanged(.active)
        try await settle("first approval recovered") { confirmed.contains(ref) }
        #expect(confirmed == [other, ref])
        #expect(kit.model.reviewToast?.ref == other)
    }

    @Test func foregroundResumeKicksHeldOutboxJobAndSettles() async throws {
        let outbox = ControlledOutbox()
        let kit = controlledKit(outbox: outbox, transport: UnexpectedTransport())
        let sending = submit(kit, approve)
        try await passTheWait(kit)
        await sending.value
        #expect(kit.model.reviewToast?.phase == .sending)

        kit.model.reviewScenePhaseChanged(.background)
        kit.model.reviewScenePhaseChanged(.active)
        try await settle("foreground resume kicked the outbox") { outbox.kickCount == 1 }
        kit.outboxAnswered(id: outbox.jobs[0].id, data: Self.detail)
        #expect(kit.model.reviewToast?.phase == .done)
        try await passTheDwell()
        try await settle("landed toast dismissed") { kit.model.reviewToast == nil }
    }

    @Test func foregroundResumeReconcilesStalledOutboxJobToLanded() async throws {
        let landedJSON = Self.detailWithApproval(id: "R_bg", login: "octocat", at: "2023-11-14T22:15:02Z")
        let outbox = ControlledOutbox()
        let kit = controlledKit(
            outbox: outbox,
            transport: ScriptedTransport { request in (landedJSON, Self.okResponse(for: request)) },
            login: "octocat"
        )
        let sending = submit(kit, approve)
        try await passTheWait(kit)
        await sending.value

        kit.model.reviewScenePhaseChanged(.background)
        kit.model.reviewScenePhaseChanged(.active)
        try await settle("outbox kicked on foreground") { outbox.kickCount == 1 }
        try await clock.advance(by: kit.model.reviewControl.foregroundGrace, afterSleepers: 1)
        try await settle("reconciled to done after foreground grace") { kit.model.reviewToast?.phase == .done }
        #expect(kit.model.reviewToast?.words == "Approved")
    }

    @Test func foregroundResumeSurfacesRetryAndReusesIdempotentHeldJob() async throws {
        let outbox = ControlledOutbox()
        let kit = controlledKit(
            outbox: outbox,
            transport: ScriptedTransport { request in (Self.detail, Self.okResponse(for: request)) },
            login: "octocat"
        )
        let sending = submit(kit, approve)
        try await passTheWait(kit)
        await sending.value

        kit.model.reviewScenePhaseChanged(.background)
        kit.model.reviewScenePhaseChanged(.active)
        try await settle("outbox kicked on foreground") { outbox.kickCount == 1 }
        try await clock.advance(by: kit.model.reviewControl.foregroundGrace, afterSleepers: 1)
        try await settle("stalled review surfaced Retry") {
            if case .failed = kit.model.reviewToast?.phase {
                return true
            }
            return false
        }

        let retry = try #require(kit.model.retryReview())
        await retry.value
        #expect(outbox.jobs.count == 1, "Retry reuses the held idempotent outbox job instead of enqueuing a duplicate")
        #expect(outbox.kickCount == 2)
        kit.outboxAnswered(id: outbox.jobs[0].id, data: Self.detail)
        #expect(kit.model.reviewToast?.phase == .done)
    }

    @Test func foregroundResumeReconcilesOrphanedOutboxJobImmediately() async throws {
        let outbox = ControlledOutbox()
        let kit = controlledKit(
            outbox: outbox,
            transport: ScriptedTransport { request in (Self.detail, Self.okResponse(for: request)) },
            login: "octocat"
        )
        let sending = submit(kit, approve)
        try await passTheWait(kit)
        await sending.value
        outbox.dropAll()

        kit.model.reviewScenePhaseChanged(.background)
        kit.model.reviewScenePhaseChanged(.active)
        try await settle("orphaned toast surfaced Retry") {
            if case .failed = kit.model.reviewToast?.phase {
                return true
            }
            return false
        }
    }

    @Test func foregroundResumeReconcilesWedgedDirectRequestToLanded() async throws {
        let landedJSON = Self.detailWithApproval(id: "R_direct", login: "octocat", at: "2023-11-14T22:15:02Z")
        let landedTransport = HangingPostTransport(detailData: landedJSON)
        let landedKit = directKit(transport: landedTransport, login: "octocat")
        _ = submit(landedKit, approve)
        try await settle("direct POST started") { landedTransport.postStarted }
        landedKit.model.reviewScenePhaseChanged(.background)
        landedKit.model.reviewScenePhaseChanged(.active)
        try await settle("wedged direct review reconciled to done") { landedKit.model.reviewToast?.phase == .done }
    }

    @Test func foregroundResumeReconcilesWedgedDirectRequestToRetry() async throws {
        let stuckTransport = HangingPostTransport(detailData: Self.detail)
        let stuckKit = directKit(transport: stuckTransport, login: "octocat")
        _ = submit(stuckKit, approve)
        try await settle("stuck direct POST started") { stuckTransport.postStarted }
        stuckKit.model.reviewScenePhaseChanged(.background)
        stuckKit.model.reviewScenePhaseChanged(.active)
        await stuckKit.model.reviewControl.reconcileTask?.value
        try await clock.advance(by: stuckKit.model.reviewControl.foregroundGrace, afterSleepers: 1)
        try await settle("wedged direct review surfaced Retry") {
            if case .failed = stuckKit.model.reviewToast?.phase {
                return true
            }
            return false
        }
    }

    @Test func watchdogBoundsSendingSoToastNeverHangsIndefinitely() async throws {
        let outbox = ControlledOutbox()
        let kit = controlledKit(
            outbox: outbox,
            transport: ScriptedTransport { request in (Self.detail, Self.okResponse(for: request)) },
            login: "octocat"
        )
        let sending = submit(kit, approve)
        try await passTheWait(kit)
        await sending.value
        #expect(kit.model.reviewToast?.phase == .sending)

        try await clock.advance(by: kit.model.reviewControl.watchdogTimeout, afterSleepers: 1)
        try await settle("watchdog transitioned stalled review to failed") {
            if case .failed = kit.model.reviewToast?.phase {
                return true
            }
            return false
        }
    }

    // MARK: - Helpers

    private func directKit(transport: any HTTPTransport, login: String? = nil) -> PRKitController {
        configuredKit(host: LiveTestHost(transport: transport, outbox: nil, login: login))
    }

    private func controlledKit(
        outbox: ControlledOutbox, transport: any HTTPTransport, login: String? = nil
    ) -> PRKitController {
        configuredKit(host: LiveTestHost(transport: transport, outbox: outbox, login: login))
    }

    private func configuredKit(host: LiveTestHost) -> PRKitController {
        let kit = PRKitController(host: host, storage: .inMemory(), network: PRNetwork(isOnline: true))
        let clock = clock
        kit.model.sleep = { try await clock.sleep(for: $0) }
        kit.model.now = { clock.now }
        kit.model.isOnline = { true }
        kit.model.reviewControl.wallNow = { Self.submittedWall }
        kit.model.reviewControl.withBackgroundTask = { _, work in await work() }
        return kit
    }

    private nonisolated static func okResponse(for request: URLRequest) -> HTTPURLResponse {
        HTTPURLResponse(
            url: request.url ?? URL(string: "https://worker.test")!, statusCode: 200, httpVersion: nil, headerFields: nil
        )!
    }

    private static func detailWithApproval(id: String, login: String, at timestamp: String) -> Data {
        Data("""
        {"url":"u","head":"h","base":"main","headBranch":"b","author":null,"isAuthor":false,"body":"","additions":0,
        "deletions":0,"changedFiles":0,"reviewDecision":"APPROVED","mergeState":"CLEAN","labels":[],"checks":[],
        "comments":{"nodes":[]},"reviews":{"nodes":[
            {"id":"\(id)","author":{"login":"\(login)","avatarUrl":null},"state":"APPROVED","body":"","submittedAt":"\(timestamp)"}
        ]},"reviewThreads":{"nodes":[]},"title":null}
        """.utf8)
    }

    private struct ScriptedTransport: HTTPTransport {
        let handler: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            try await handler(request)
        }
    }

    private final class HangingPostTransport: HTTPTransport, @unchecked Sendable {
        private let detailData: Data
        private let started = Mutex(false)

        var postStarted: Bool {
            started.withLock { $0 }
        }

        init(detailData: Data) {
            self.detailData = detailData
        }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            if request.httpMethod == "POST" {
                started.withLock { $0 = true }
                let wait = AsyncStream<Void>.makeStream()
                for await _ in wait.stream {}
                throw CancellationError()
            }
            return (detailData, PRReviewToastRecoveryTests.okResponse(for: request))
        }
    }

    @MainActor
    private final class ControlledOutbox: PRKitOutbox {
        private(set) var jobs: [(id: String, job: PROutboxJob)] = []
        private(set) var kickCount = 0

        func enqueue(_ job: PROutboxJob) async throws -> String {
            let id = "job-\(jobs.count + 1)"
            jobs.append((id, job))
            return id
        }

        func isQueued(_ kind: PROutboxJob.Kind, about ref: PullRequestRef) -> Bool {
            jobs.contains { $0.job.kind == kind && $0.job.ref == ref }
        }

        func holds(job id: String, about _: PullRequestRef) -> Bool {
            jobs.contains { $0.id == id }
        }

        func kick() async {
            kickCount += 1
        }

        func dropAll() {
            jobs.removeAll()
        }
    }

    @MainActor
    private final class LiveTestHost: PRKitHost {
        let access: PRViewerAccess
        let configuration: PRKitConfiguration
        let transport: any HTTPTransport
        let outbox: (any PRKitOutbox)?
        let apnsEnvironment = "sandbox"
        let samples: PRSampleSet? = nil
        let launchOptions = PRKitLaunchOptions.none

        init(transport: any HTTPTransport, outbox: (any PRKitOutbox)?, login: String?) {
            self.transport = transport
            self.outbox = outbox
            access = transport is UnexpectedTransport
                ? .offline
                : PRViewerAccess(baseURL: { URL(string: "https://worker.test")! }, bearer: { "tok" }, discard: {})
            configuration = PRKitConfiguration(features: [.askAI], orgDefault: .everyOwner, login: login)
        }

        func log(_: String) {}
        func receive(_: PRKitEvent) {}
    }
}
