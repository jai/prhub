import PRKitCore
import PRKitDesign
import SwiftUI

/// A review on its way after its box has closed: the toast follows it from the tap to GitHub's answer (DESIGN.md,
/// "Toast"). One at a time; a new review takes its place.
struct PRReviewToast: Identifiable, Equatable {
    enum Phase: Equatable {
        case sending
        /// Saved in the host's outbox while the phone is offline: it goes when it is back.
        case waitingForNetwork
        case done
        case failed(String)
    }

    let id = UUID()
    let ref: PullRequestRef
    let write: PRWrite
    /// The line comments that went with it: back on the PR if it fails, gone again if Retry sends them.
    let drafts: [PRDraftComment]
    /// The head it answers and Jai's answer in the Worker's words (`PRComposerTarget.answer`), so the list marks the
    /// PR answered from the moment GitHub takes it.
    let head: String
    let answer: String?
    var phase = Phase.sending
    /// The outbox's id for it, once saved there: a later answer or refusal finds the toast by it.
    var job: String?
    /// Wall-clock start of the current send attempt, used to verify whether the review landed during reconciliation.
    var submittedAt: Date = .now
    /// Entry IDs already on the PR before this submit started, so reconciliation never mistakes an older review for it.
    let knownIDs: Set<String>
    /// The PR's screen, while it is open: told what became of the review, so it shows the drafts and words again.
    let settle: @MainActor (Phase, PullRequestDetail?) -> Void

    init(
        ref: PullRequestRef, write: PRWrite, drafts: [PRDraftComment], head: String, answer: String?,
        phase: Phase = .sending, job: String? = nil,
        submittedAt: Date = .now, knownIDs: Set<String> = [],
        settle: @escaping @MainActor (Phase, PullRequestDetail?) -> Void
    ) {
        self.ref = ref
        self.write = write
        self.drafts = drafts
        self.head = head
        self.answer = answer
        self.phase = phase
        self.job = job
        self.submittedAt = submittedAt
        self.knownIDs = knownIDs
        self.settle = settle
    }

    static func == (lhs: PRReviewToast, rhs: PRReviewToast) -> Bool {
        lhs.id == rhs.id && lhs.phase == rhs.phase
    }

    var words: String {
        switch phase {
        case .sending: isComment ? "Posting comment…" : "Submitting review…"
        case .waitingForNetwork: "Saved on this phone. It goes when you're online."
        case .done: doneWords
        case let .failed(reason): "\(isComment ? "Comment" : "Review") not sent. \(reason)"
        }
    }

    /// A standalone conversation comment, line comment, or reply.
    var isComment: Bool {
        switch write {
        case .comment, .line, .reply: true
        default: false
        }
    }

    private var doneWords: String {
        let event: PRReviewEvent
        switch write {
        case let .review(sent, _, _, _), let .pendingSubmit(sent, _): event = sent
        default: return "Comment posted"
        }
        return switch event {
        case .approve: "Approved"
        case .requestChanges: "Changes requested"
        case .comment: "Comment posted"
        }
    }

    /// The full bar is a confirmation that GitHub accepted the send.
    var showsConfirmationBar: Bool {
        phase == .done
    }

    var icon: AppIcon? {
        switch phase {
        case .sending: nil
        case .waitingForNetwork: .offline
        case .done: .done
        case .failed: .problem
        }
    }

    var tone: Color {
        switch phase {
        case .sending: .secondary
        case .waitingForNetwork: .toneWaiting
        case .done: .toneGood
        case .failed: .toneBad
        }
    }

    private static let reconcileClockSkewSeconds: TimeInterval = 30

    /// Whether `detail` shows this submission already landed on GitHub (used when reconciling after app suspension or
    /// a lost response). Conservative: returns false if there is any ambiguity.
    func hasLanded(in detail: PullRequestDetail, login: String?) -> Bool {
        let cutoff = submittedAt.addingTimeInterval(-Self.reconcileClockSkewSeconds)
        switch write {
        case .review, .pendingSubmit:
            return postedReviewAt(in: detail, login: login) != nil
        case let .comment(body):
            return commentLanded(in: detail, body: body, login: login, cutoff: cutoff)
        case let .line(path, line, _, body, _):
            return lineLanded(in: detail, path: path, line: line, body: body, login: login, cutoff: cutoff)
        case let .reply(threadID, body):
            return replyLanded(in: detail, threadID: threadID, body: body, login: login, cutoff: cutoff)
        default:
            return false
        }
    }

    /// GitHub's submission time can precede the outbox's receipt, including when the reviewer has already been asked again.
    func postedReviewAt(in detail: PullRequestDetail, login: String?) -> Date? {
        Self.postedReview(
            write, in: detail, knownIDs: knownIDs, since: submittedAt, login: login, clockSkew: Self.reconcileClockSkewSeconds
        )
    }

    /// When `write`, a review sent at `submittedAt`, is in `detail`: a review that is not one of `knownIDs`, by `login`,
    /// of its event and words, that GitHub timed no more than `clockSkew` before it. Nil while it is not there, and for
    /// any other write.
    static func postedReview(
        _ write: PRWrite, in detail: PullRequestDetail, knownIDs: Set<String>, since submittedAt: Date, login: String?,
        clockSkew: TimeInterval
    ) -> Date? {
        let event: PRReviewEvent
        let body: String
        switch write {
        case let .review(sent, words, _, _), let .pendingSubmit(sent, words):
            (event, body) = (sent, words)
        default:
            return nil
        }
        let cutoff = submittedAt.addingTimeInterval(-clockSkew)
        let expectedState = switch event {
        case .approve: "APPROVED"
        case .requestChanges: "CHANGES_REQUESTED"
        case .comment: "COMMENTED"
        }
        let expectedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return detail.reviews.nodes.first { review in
            guard !knownIDs.contains(review.id),
                  review.state.uppercased() == expectedState,
                  Self.matchesAuthor(review.author, login: login),
                  let submitted = review.submittedAt, submitted >= cutoff
            else {
                return false
            }
            return expectedBody.isEmpty || review.body.trimmingCharacters(in: .whitespacesAndNewlines) == expectedBody
        }?.submittedAt
    }

    private func commentLanded(in detail: PullRequestDetail, body: String, login: String?, cutoff: Date) -> Bool {
        let expectedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return detail.comments.nodes.contains { comment in
            !knownIDs.contains(comment.id)
                && Self.matchesAuthor(comment.author, login: login)
                && comment.createdAt >= cutoff
                && comment.body.trimmingCharacters(in: .whitespacesAndNewlines) == expectedBody
        }
    }

    private func lineLanded(
        in detail: PullRequestDetail, path: String, line: Int, body: String, login: String?, cutoff: Date
    ) -> Bool {
        let expectedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return detail.reviewThreads.nodes.contains { thread in
            guard thread.path == path, thread.line == line else {
                return false
            }
            return thread.comments.nodes.contains { comment in
                !knownIDs.contains(comment.id)
                    && Self.matchesAuthor(comment.author, login: login)
                    && comment.createdAt >= cutoff
                    && comment.body.trimmingCharacters(in: .whitespacesAndNewlines) == expectedBody
            }
        }
    }

    private func replyLanded(
        in detail: PullRequestDetail, threadID: String, body: String, login: String?, cutoff: Date
    ) -> Bool {
        let expectedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let thread = detail.reviewThreads.nodes.first(where: { $0.id == threadID }) else {
            return false
        }
        return thread.comments.nodes.contains { comment in
            !knownIDs.contains(comment.id)
                && Self.matchesAuthor(comment.author, login: login)
                && comment.createdAt >= cutoff
                && comment.body.trimmingCharacters(in: .whitespacesAndNewlines) == expectedBody
        }
    }

    private static func matchesAuthor(_ author: PullRequestDetail.Author?, login: String?) -> Bool {
        guard let login, !login.isEmpty else {
            return true
        }
        return author?.login.caseInsensitiveCompare(login) == .orderedSame
    }
}

/// Context captured when a review leaves its composer, including pre-existing entry IDs for post-suspend reconciliation.
struct PRReviewContext {
    let ref: PullRequestRef
    let drafts: [PRDraftComment]
    let head: String
    let answer: String?
    var knownIDs: Set<String> = []
}

/// Runtime task handles, timeouts, and scene-phase state for `PRReviewToast` submissions.
@MainActor
final class PRReviewControl {
    var fixtureSubmissions = 0
    var scenePhase = ScenePhase.active
    var didEnterBackground = false
    var sendTask: Task<Void, Never>?
    var sendToken: UUID?
    /// Replacing the visible toast leaves its submission alive until its own answer arrives.
    var backgroundReviews: [UUID: (toast: PRReviewToast, task: Task<Void, Never>?)] = [:]
    var watchdogTask: Task<Void, Never>?
    var reconcileTask: Task<Void, Never>?
    var reconcilingToastID: UUID?
    /// Bounded wait after an outbox write passes `answerWait` before reconciling with the server.
    var watchdogTimeout: Duration = .seconds(30)
    /// Bounded wait for a direct (no-outbox) review submission before reconciling with the server.
    var directSendTimeout: Duration = .seconds(45)
    /// Grace window after kicking the outbox on foreground return before reconciling with the server.
    var foregroundGrace: Duration = .seconds(10)
    /// Injectable wall-clock time for deterministic unit tests.
    var wallNow: @Sendable () -> Date = { .now }
    /// Confirmed reviews the model follows to their stored copy (`PRsModel.followConfirmedReview`).
    let follows = PRReviewFollows()
    /// Injectable iOS background-task wrapper (uses `UIApplication.beginBackgroundTask` on iOS, passthrough on macOS).
    var withBackgroundTask: @MainActor (String, @escaping @MainActor () async -> Void) async -> Void = { name, work in
        await PRPlatform.withBackgroundTask(named: name, work)
    }

    func cancelSend() {
        sendToken = nil
        sendTask?.cancel()
        sendTask = nil
    }

    func cancelWatchdog() {
        watchdogTask?.cancel()
        watchdogTask = nil
    }

    func cancelReconcile() {
        reconcilingToastID = nil
        reconcileTask?.cancel()
        reconcileTask = nil
    }

    func cancelAll() {
        cancelSend()
        cancelWatchdog()
        cancelReconcile()
    }

    func replaceToast(_ previous: PRReviewToast?) {
        if let previous, previous.phase == .sending || previous.phase == .waitingForNetwork {
            backgroundReviews[previous.id] = (previous, sendTask)
            sendTask = nil
        }
        cancelAll()
    }

    func reset() {
        cancelAll()
        follows.cancelAll()
        for review in backgroundReviews.values {
            review.task?.cancel()
        }
        backgroundReviews.removeAll()
    }
}

extension PRsModel {
    private enum ReviewReconcileTrigger {
        case foreground, watchdog
    }

    /// Sends a review whose box has already closed, through the outbox where the host has one, so it survives the app
    /// going to the background. The toast says each step; a refusal stays on it with Retry.
    @discardableResult
    func submitReview(
        _ write: PRWrite, to ref: PullRequestRef, drafts: [PRDraftComment], head: String, answer: String?,
        settle: @escaping @MainActor (PRReviewToast.Phase, PullRequestDetail?) -> Void
    ) -> Task<Void, Never> {
        submitReview(
            write, context: PRReviewContext(ref: ref, drafts: drafts, head: head, answer: answer), settle: settle
        )
    }

    @discardableResult
    func submitReview(
        _ write: PRWrite, context: PRReviewContext,
        settle: @escaping @MainActor (PRReviewToast.Phase, PullRequestDetail?) -> Void
    ) -> Task<Void, Never> {
        if samples?.countReviewSubmissions == true {
            reviewControl.fixtureSubmissions += 1
        }
        reviewControl.replaceToast(reviewToast)
        let toast = PRReviewToast(
            ref: context.ref, write: write, drafts: context.drafts, head: context.head, answer: context.answer,
            submittedAt: reviewControl.wallNow(), knownIDs: context.knownIDs, settle: settle
        )
        withAnimation(AppMotion.fold) { reviewToast = toast }
        return startReviewSend(toast)
    }

    /// Sends the toast's review again, its line comments with it. If the host's outbox still holds the previous
    /// idempotent job (`client_ref`), kicks that job instead of enqueuing a duplicate write.
    @discardableResult
    func retryReview() -> Task<Void, Never>? {
        guard var toast = reviewToast, case .failed = toast.phase else {
            return nil
        }
        reviewControl.cancelAll()
        let heldJob = toast.job.flatMap { job in
            outbox?.holds(job: job, about: toast.ref) == true ? job : nil
        }
        toast.phase = .sending
        if heldJob == nil {
            toast.submittedAt = reviewControl.wallNow()
        }
        toast.job = heldJob
        removeDrafts(toast.drafts, from: toast.ref)
        withAnimation(AppMotion.swap) { reviewToast = toast }
        toast.settle(.sending, nil)
        if PRWriteKind(toast.write) == .approve {
            recordApproval(.submit, toast.ref)
        }
        if let heldJob {
            return startReviewRetryOfHeldJob(toast, job: heldJob)
        }
        return startReviewSend(toast)
    }

    func dismissReviewToast() {
        let pendingJob = reviewToast?.job
        reviewControl.cancelAll()
        withAnimation(AppMotion.fold) { reviewToast = nil }
        if let pendingJob, let outbox {
            Task { _ = await outbox.cancel(pendingJob) }
        }
    }

    /// Tracks scene transitions so returning from background kicks any stalled outbox job or reconciles a wedged
    /// review request.
    func reviewScenePhaseChanged(_ phase: ScenePhase) {
        let previous = reviewControl.scenePhase
        guard phase != previous else {
            return
        }
        reviewControl.scenePhase = phase
        if phase == .background {
            reviewControl.didEnterBackground = true
        } else if phase == .active, reviewControl.didEnterBackground {
            reviewControl.didEnterBackground = false
            reconcileReviewToastOnForeground()
            reconcileBackgroundReviews()
        }
    }

    /// A displaced review can lose its answer while the app is suspended, even when the visible toast has ended.
    private func reconcileBackgroundReviews() {
        guard samples == nil, isOnline(), !reviewControl.backgroundReviews.isEmpty else { return }
        let pending = reviewControl.backgroundReviews.values.map(\.toast)
        Task { [weak self] in
            guard let self else { return }
            for toast in pending {
                guard reviewControl.backgroundReviews[toast.id] != nil,
                      let landed = await fetchLandedDetail(for: toast),
                      reviewControl.backgroundReviews[toast.id] != nil
                else { continue }
                land(toast.id, detail: landed)
                if let job = toast.job, let outbox {
                    _ = await outbox.cancel(job)
                }
            }
        }
    }

    /// Called when connectivity returns: promotes a waiting toast back to `.sending` with a watchdog, or reconciles an
    /// already `.sending` toast.
    func reviewNetworkReturned() {
        guard let toast = reviewToast, samples == nil, isOnline() else {
            return
        }
        switch toast.phase {
        case .waitingForNetwork:
            update(toast.id) { $0.phase = .sending }
            reconcileReviewToastOnForeground()
        case .sending:
            reconcileReviewToastOnForeground()
        case .done, .failed:
            break
        }
    }

    /// Reconciles an in-flight review toast on foreground return so app suspension never leaves `.sending` stuck.
    @discardableResult
    func reconcileReviewToastOnForeground() -> Task<Void, Never>? {
        guard let toast = reviewToast, toast.phase == .sending, samples == nil else {
            return nil
        }
        if reviewControl.reconcilingToastID == toast.id, let existing = reviewControl.reconcileTask {
            return existing
        }
        reviewControl.cancelReconcile()
        reviewControl.reconcilingToastID = toast.id
        let task = Task { [weak self] in
            defer {
                if self?.reviewControl.reconcilingToastID == toast.id {
                    self?.reviewControl.reconcilingToastID = nil
                    self?.reviewControl.reconcileTask = nil
                }
            }
            await self?.reconcileSendingReview(toast.id, trigger: .foreground)
        }
        reviewControl.reconcileTask = task
        return task
    }

    private func startReviewSend(_ toast: PRReviewToast) -> Task<Void, Never> {
        let token = UUID()
        reviewControl.sendToken = token
        let task = Task { [weak self] in
            guard let self else {
                return
            }
            defer {
                if reviewControl.sendToken == token {
                    reviewControl.sendToken = nil
                    reviewControl.sendTask = nil
                }
            }
            await reviewControl.withBackgroundTask("PRReviewSubmit") { [weak self] in
                await self?.send(toast, token: token)
            }
        }
        reviewControl.sendTask = task
        return task
    }

    private func startReviewRetryOfHeldJob(_ toast: PRReviewToast, job: String) -> Task<Void, Never> {
        let token = UUID()
        reviewControl.sendToken = token
        let task = Task { [weak self] in
            guard let self else {
                return
            }
            defer {
                if reviewControl.sendToken == token {
                    reviewControl.sendToken = nil
                    reviewControl.sendTask = nil
                }
            }
            await reviewControl.withBackgroundTask("PRReviewSubmit") { [weak self] in
                guard let self else {
                    return
                }
                await outbox?.kick()
                guard !Task.isCancelled else {
                    if reviewControl.sendToken == token {
                        fail(toast.id, Self.interruptedMessage, clearJob: false)
                    }
                    return
                }
                guard reviewToast?.id == toast.id, reviewToast?.phase == .sending else {
                    return
                }
                if outbox?.holds(job: job, about: toast.ref) == true {
                    armReviewWatchdog(for: toast.id, timeout: reviewControl.watchdogTimeout)
                } else {
                    await reconcileOrphanedOrDirectReview(toast)
                }
            }
        }
        reviewControl.sendTask = task
        return task
    }

    private func send(_ toast: PRReviewToast, token: UUID) async {
        if let samples {
            if let waitForResponse = samples.waitForReviewResponse {
                await waitForResponse()
            } else {
                try? await Task.sleep(for: samples.reviewDelay)
            }
            if let refusal = samples.refusesFirstReview, !sampleReviewRefused {
                sampleReviewRefused = true
                fail(toast.id, PRWorkerError.refused(refusal).localizedDescription, clearJob: true)
                return
            }
        }
        // With the review on GitHub, what is still unsent goes first, in the PR's order: the submit carries it.
        if case .pendingSubmit = toast.write {
            await pendingSync.sync(toast.ref).value
        }
        if Task.isCancelled {
            handleCancelledSend(toast.id, token: token)
            return
        }
        if outbox == nil, samples == nil, reviewToast?.id == toast.id {
            armReviewWatchdog(for: toast.id, timeout: reviewControl.directSendTimeout)
        }
        do {
            let outcome = try await write(toast.write, to: toast.ref) { job in
                update(toast.id) { $0.job = job }
            }
            switch outcome {
            case let .posted(detail):
                land(toast.id, detail: detail)
            case .confirmed:
                // GitHub has it: Approved now. The model follows the PR's row to the new detail (`followConfirmedReview`).
                land(toast.id, detail: nil)
            case .queued(.waitingForNetwork):
                if reviewToast?.id == toast.id {
                    reviewControl.cancelWatchdog()
                }
                update(toast.id) { $0.phase = .waitingForNetwork }
            case .queued(.sending):
                if reviewToast?.id == toast.id {
                    armReviewWatchdog(for: toast.id, timeout: reviewControl.watchdogTimeout)
                }
            }
        } catch {
            await handleSendError(error, toastID: toast.id, token: token)
        }
    }

    private func handleCancelledSend(_ toastID: UUID, token: UUID) {
        guard reviewControl.sendToken == token,
              let current = reviewToast, current.id == toastID, current.phase == .sending
        else {
            return
        }
        let stillHeld = current.job.map { outbox?.holds(job: $0, about: current.ref) == true } ?? false
        fail(toastID, Self.interruptedMessage, clearJob: !stillHeld)
    }

    private func handleSendError(_ error: any Error, toastID: UUID, token: UUID) async {
        if let urlError = error as? URLError,
           urlError.code == .networkConnectionLost || urlError.code == .timedOut,
           samples == nil, isOnline(),
           let toast = reviewControl.backgroundReviews[toastID]?.toast ?? reviewToast, toast.id == toastID,
           let landed = await fetchLandedDetail(for: toast)
        {
            land(toastID, detail: landed)
            return
        }
        if let previous = reviewControl.backgroundReviews.removeValue(forKey: toastID)?.toast {
            restore(previous, reason: error.localizedDescription)
            let words = previous.write.refusal(on: previous.ref, reason: error.localizedDescription)
            refuseLate(words, of: .write)
            return
        }
        guard reviewControl.sendToken == token,
              let current = reviewToast, current.id == toastID, current.phase == .sending
        else {
            return
        }
        if error is CancellationError || (error as? URLError)?.code == .cancelled {
            handleCancelledSend(toastID, token: token)
            return
        }
        fail(toastID, error.localizedDescription, clearJob: true)
    }

    private func armReviewWatchdog(for id: UUID, timeout: Duration) {
        reviewControl.cancelWatchdog()
        guard timeout > .zero else {
            return
        }
        let sleep = sleep
        reviewControl.watchdogTask = Task { [weak self] in
            do {
                try await sleep(timeout)
            } catch {
                return
            }
            guard !Task.isCancelled else {
                return
            }
            await self?.reconcileSendingReview(id, trigger: .watchdog)
        }
    }

    private func reconcileSendingReview(_ id: UUID, trigger: ReviewReconcileTrigger) async {
        guard let toast = reviewToast, toast.id == id, toast.phase == .sending, samples == nil else {
            return
        }
        if !isOnline() {
            if let job = toast.job, let outbox, outbox.holds(job: job, about: toast.ref) {
                reviewControl.cancelWatchdog()
                update(id) { $0.phase = .waitingForNetwork }
            } else if trigger == .watchdog || reviewControl.sendTask == nil {
                reviewControl.cancelSend()
                fail(id, "No internet connection. Try again.", clearJob: true)
            }
            return
        }
        if let outbox, let job = toast.job, outbox.holds(job: job, about: toast.ref) {
            await reconcileHeldOutboxJob(toast, job: job, outbox: outbox, trigger: trigger)
        } else if let outbox, let job = toast.job, !outbox.holds(job: job, about: toast.ref) {
            reviewControl.cancelSend()
            await reconcileOrphanedOrDirectReview(toast)
        } else {
            await reconcileDirectReview(toast, trigger: trigger)
        }
    }

    private func reconcileHeldOutboxJob(
        _ toast: PRReviewToast, job: String, outbox: any PRKitOutbox, trigger: ReviewReconcileTrigger
    ) async {
        if trigger == .foreground {
            await outbox.kick()
            guard reviewToast?.id == toast.id, reviewToast?.phase == .sending else {
                return
            }
            if !outbox.holds(job: job, about: toast.ref) {
                reviewControl.cancelSend()
                await reconcileOrphanedOrDirectReview(toast)
            } else {
                armReviewWatchdog(for: toast.id, timeout: reviewControl.foregroundGrace)
            }
            return
        }
        if let landed = await fetchLandedDetail(for: toast) {
            reviewControl.cancelSend()
            _ = await outbox.cancel(job)
            land(toast.id, detail: landed)
            return
        }
        guard reviewToast?.id == toast.id, reviewToast?.phase == .sending else {
            return
        }
        reviewControl.cancelSend()
        let stillHeld = outbox.holds(job: job, about: toast.ref)
        fail(toast.id, Self.stalledMessage, clearJob: !stillHeld)
    }

    private func reconcileDirectReview(_ toast: PRReviewToast, trigger: ReviewReconcileTrigger) async {
        if trigger == .foreground, reviewControl.sendTask != nil {
            if let landed = await fetchLandedDetail(for: toast) {
                reviewControl.cancelSend()
                land(toast.id, detail: landed)
                return
            }
            guard reviewToast?.id == toast.id, reviewToast?.phase == .sending else {
                return
            }
            if reviewControl.sendTask != nil {
                armReviewWatchdog(for: toast.id, timeout: reviewControl.foregroundGrace)
                return
            }
        }
        reviewControl.cancelSend()
        await reconcileOrphanedOrDirectReview(toast)
    }

    private func reconcileOrphanedOrDirectReview(_ toast: PRReviewToast) async {
        if let landed = await fetchLandedDetail(for: toast) {
            land(toast.id, detail: landed)
            return
        }
        guard reviewToast?.id == toast.id, reviewToast?.phase == .sending else {
            return
        }
        fail(toast.id, Self.stalledMessage, clearJob: true)
    }

    private func fetchLandedDetail(for toast: PRReviewToast) async -> PullRequestDetail? {
        guard let data = try? await client.liveDetail(toast.ref),
              let detail = try? PullRequestDetail.decode(data),
              toast.hasLanded(in: detail, login: configuration.login)
        else {
            return nil
        }
        return detail
    }

    private static let interruptedMessage = "Submission was interrupted. Try again."
    private static let stalledMessage = "Couldn't confirm it was sent. Try again."

    /// The outbox's answer after its wait: the toast's review landed.
    func reviewLanded(job: String, data: Data) -> Bool {
        guard let toast = reviewForJob(job) else {
            return false
        }
        let outcome = try? PRWriteOutcome.answered(data, askedForConfirmation: toast.write.asksForConfirmation)
        land(toast.id, detail: outcome?.posted)
        if case .confirmed = outcome {
            return true // The Worker is still reading the PR back: the model follows its row (`followConfirmedReview`).
        }
        Task { await refresh(.pull) }
        return true
    }

    /// The outbox's refusal after its wait: said on the toast, with Retry, rather than on the list.
    func reviewRefused(job: String, reason: String) -> Bool {
        guard let toast = reviewForJob(job) else {
            return false
        }
        fail(toast.id, reason, clearJob: true)
        return true
    }

    private func reviewForJob(_ job: String) -> PRReviewToast? {
        if let toast = reviewToast, toast.job == job {
            return toast
        }
        return reviewControl.backgroundReviews.values.first { $0.toast.job == job }?.toast
    }

    private func land(_ id: UUID, detail: PullRequestDetail?) {
        if let previous = reviewControl.backgroundReviews.removeValue(forKey: id)?.toast {
            confirm(previous, detail: detail)
            return
        }
        guard let toast = reviewToast, toast.id == id else {
            return
        }
        reviewControl.cancelWatchdog()
        reviewControl.cancelReconcile()
        update(id) {
            $0.phase = .done
            $0.job = nil
        }
        confirm(toast, detail: detail)
        Task {
            try? await self.sleep(samples?.reviewDwell ?? ToastStyle.dwell)
            if reviewToast?.id == id {
                dismissReviewToast()
            }
        }
    }

    private func confirm(_ toast: PRReviewToast, detail: PullRequestDetail?) {
        if let answer = toast.answer {
            let sentAt = detail.flatMap { toast.postedReviewAt(in: $0, login: configuration.login) }
            noteAnswer(answer, on: toast.ref, head: toast.head, sentAt: sentAt ?? .now)
        }
        if PRWriteKind(toast.write) == .approve {
            recordApproval(.success, toast.ref)
        }
        if detail == nil, case .pendingSubmit = toast.write {
            // GitHub took the pending review, and no detail came back to say so: none of its comments is pending now.
            pendingSync.submitted(toast.ref)
        }
        toast.settle(.done, detail)
        if detail == nil {
            followConfirmedReview(toast)
        }
    }

    /// A refusal gives the line comments back to the PR, so dismissing the toast loses nothing but the words.
    private func fail(_ id: UUID, _ reason: String, clearJob: Bool) {
        if let previous = reviewControl.backgroundReviews.removeValue(forKey: id)?.toast {
            restore(previous, reason: reason)
            return
        }
        guard let toast = reviewToast, toast.id == id else {
            return
        }
        reviewControl.cancelWatchdog()
        reviewControl.cancelReconcile()
        update(id) {
            $0.phase = .failed(reason)
            if clearJob {
                $0.job = nil
            }
        }
        restore(toast, reason: reason)
    }

    private func restore(_ toast: PRReviewToast, reason: String) {
        let store = draftStore
        let kept = store.load(toast.ref)
        store.save(kept + toast.drafts.filter { !kept.contains($0) }, for: toast.ref)
        if PRWriteKind(toast.write) == .approve {
            recordApproval(.failure, toast.ref)
        }
        toast.settle(.failed(reason), nil)
    }

    private func removeDrafts(_ drafts: [PRDraftComment], from ref: PullRequestRef) {
        let store = draftStore
        store.save(store.load(ref).filter { !drafts.contains($0) }, for: ref)
    }

    private func update(_ id: UUID, _ change: (inout PRReviewToast) -> Void) {
        if var previous = reviewControl.backgroundReviews[id] {
            change(&previous.toast)
            reviewControl.backgroundReviews[id] = previous
            return
        }
        guard var toast = reviewToast, toast.id == id else {
            return
        }
        change(&toast)
        withAnimation(AppMotion.swap) { reviewToast = toast }
    }
}
