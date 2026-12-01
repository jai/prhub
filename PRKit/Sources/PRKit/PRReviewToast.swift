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
    /// When the current send attempt started, so every screen renders the bar at the same progress instead of restarting.
    var startedAt: ContinuousClock.Instant = .now
    /// The PR's screen, while it is open: told what became of the review, so it shows the drafts and words again.
    let settle: @MainActor (Phase, PullRequestDetail?) -> Void

    static func == (lhs: PRReviewToast, rhs: PRReviewToast) -> Bool {
        lhs.id == rhs.id && lhs.phase == rhs.phase && lhs.startedAt == rhs.startedAt
    }

    var words: String {
        switch phase {
        case .sending: isComment ? "Posting comment…" : "Submitting review…"
        case .waitingForNetwork: "Saved on this phone. It goes when you're online."
        case .done: doneWords
        case let .failed(reason): "\(isComment ? "Comment" : "Review") not sent. \(reason)"
        }
    }

    /// The bar's Comment with no line comments waiting, a line's Comment now, or a reply: a comment, not a review.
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

    /// The bar along its foot follows a review going or landed; waiting offline or refused, it has nothing to follow.
    var showsProgress: Bool {
        switch phase {
        case .sending, .done: true
        case .waitingForNetwork, .failed: false
        }
    }

    /// How far the bar has filled at `now`: eases towards `ToastStyle.progressWhileSending` over
    /// `ToastStyle.progressDuration` while sending, whole once it has landed, zero otherwise.
    /// Derived from `startedAt` so every screen and any re-created toast renders the same progress.
    func progress(at now: ContinuousClock.Instant) -> Double {
        switch phase {
        case .sending:
            let duration = ToastStyle.progressDuration.seconds
            guard duration > 0 else {
                return ToastStyle.progressWhileSending
            }
            let elapsed = max(0, (now - startedAt).seconds)
            let fraction = min(1, elapsed / duration)
            let remaining = 1 - fraction
            let eased = 1 - remaining * remaining * remaining
            return eased * ToastStyle.progressWhileSending
        case .done:
            return 1
        case .waitingForNetwork, .failed:
            return 0
        }
    }

    /// How long remains until the sending bar reaches `ToastStyle.progressWhileSending`, or `.zero` once there or not
    /// sending.
    func remainingProgressDuration(at now: ContinuousClock.Instant) -> Duration {
        guard phase == .sending else {
            return .zero
        }
        let elapsed = now - startedAt
        if elapsed >= ToastStyle.progressDuration {
            return .zero
        }
        return ToastStyle.progressDuration - max(.zero, elapsed)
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
}

extension PRsModel {
    /// Sends a review whose box has already closed, through the outbox where the host has one, so it survives the app
    /// going to the background. The toast says each step; a refusal stays on it with Retry.
    @discardableResult
    func submitReview(
        _ write: PRWrite, to ref: PullRequestRef, drafts: [PRDraftComment], head: String, answer: String?,
        settle: @escaping @MainActor (PRReviewToast.Phase, PullRequestDetail?) -> Void
    ) -> Task<Void, Never> {
        let toast = PRReviewToast(
            ref: ref, write: write, drafts: drafts, head: head, answer: answer, startedAt: now(), settle: settle
        )
        withAnimation(AppMotion.fold) { reviewToast = toast }
        return Task { await send(toast) }
    }

    /// Sends the toast's review again, its line comments with it.
    @discardableResult
    func retryReview() -> Task<Void, Never>? {
        guard var toast = reviewToast, case .failed = toast.phase else {
            return nil
        }
        toast.phase = .sending
        toast.startedAt = now()
        toast.job = nil
        removeDrafts(toast.drafts, from: toast.ref)
        withAnimation(AppMotion.swap) { reviewToast = toast }
        toast.settle(.sending, nil)
        return Task { await send(toast) }
    }

    func dismissReviewToast() {
        withAnimation(AppMotion.fold) { reviewToast = nil }
    }

    private func send(_ toast: PRReviewToast) async {
        if let samples {
            try? await Task.sleep(for: samples.reviewDelay)
            if let refusal = samples.refusesFirstReview, !sampleReviewRefused {
                sampleReviewRefused = true
                fail(toast.id, PRWorkerError.refused(refusal).localizedDescription)
                return
            }
        }
        // With the review on GitHub, what is still unsent goes first, in the PR's order: the submit carries it.
        if case .pendingSubmit = toast.write {
            await pendingSync.sync(toast.ref).value
        }
        do {
            let outcome = try await write(toast.write, to: toast.ref) { job in
                update(toast.id) { $0.job = job }
            }
            switch outcome {
            case let .posted(detail): land(toast.id, detail: detail)
            case .queued(.waitingForNetwork): update(toast.id) { $0.phase = .waitingForNetwork }
            case .queued(.sending): break
            }
        } catch {
            fail(toast.id, error.localizedDescription)
        }
    }

    /// The outbox's answer after its wait: the toast's review landed.
    func reviewLanded(job: String, data: Data) -> Bool {
        guard let toast = reviewToast, toast.job == job else {
            return false
        }
        land(toast.id, detail: try? PullRequestDetail.decode(data))
        Task { await refresh(.pull) }
        return true
    }

    /// The outbox's refusal after its wait: said on the toast, with Retry, rather than on the list.
    func reviewRefused(job: String, reason: String) -> Bool {
        guard let toast = reviewToast, toast.job == job else {
            return false
        }
        fail(toast.id, reason)
        return true
    }

    private func land(_ id: UUID, detail: PullRequestDetail?) {
        guard let toast = reviewToast, toast.id == id else {
            return
        }
        if let answer = toast.answer {
            noteAnswer(answer, on: toast.ref, head: toast.head)
        }
        update(id) { $0.phase = .done }
        toast.settle(.done, detail)
        Task {
            try? await self.sleep(samples?.reviewDwell ?? ToastStyle.dwell)
            if reviewToast?.id == id {
                dismissReviewToast()
            }
        }
    }

    /// A refusal gives the line comments back to the PR, so dismissing the toast loses nothing but the words.
    private func fail(_ id: UUID, _ reason: String) {
        guard let toast = reviewToast, toast.id == id else {
            return
        }
        let store = draftStore
        let kept = store.load(toast.ref)
        store.save(kept + toast.drafts.filter { !kept.contains($0) }, for: toast.ref)
        update(id) { $0.phase = .failed(reason) }
        toast.settle(.failed(reason), nil)
    }

    private func removeDrafts(_ drafts: [PRDraftComment], from ref: PullRequestRef) {
        let store = draftStore
        store.save(store.load(ref).filter { !drafts.contains($0) }, for: ref)
    }

    private func update(_ id: UUID, _ change: (inout PRReviewToast) -> Void) {
        guard var toast = reviewToast, toast.id == id else {
            return
        }
        change(&toast)
        withAnimation(AppMotion.swap) { reviewToast = toast }
    }
}

extension View {
    /// The review's toast on each screen of a PR stack, the list's included: just under the nav bar, never over it, so
    /// Back stays in reach while a review goes (Jai's feedback, build 305).
    func reviewToast(_ model: PRsModel) -> some View {
        overlay(alignment: .top) { PRReviewToastView(model: model) }
    }
}

/// The review's toast at the top of the screen, under the nav bar, over whatever is open: it slides down from under the
/// bar, changes its words in place while a bar along its foot fills, and slides back up once GitHub has the review. A
/// failure stays, with the reason, Retry and a way to put it away.
struct PRReviewToastView: View {
    let model: PRsModel

    var body: some View {
        ZStack {
            if let toast = model.reviewToast {
                PRReviewToastBox(toast: toast, model: model)
                    .id(toast.id)
                    .transition(.offset(y: -ToastStyle.travel).combined(with: .opacity))
            }
        }
        .animation(AppMotion.fold, value: model.reviewToast?.id)
        .sensoryFeedback(trigger: model.reviewToast?.phase) { _, phase in
            switch phase {
            case .done: .success
            case .failed: .error
            default: nil
            }
        }
    }
}

/// One toast: its mark, words and buttons, and the bar that follows the review.
private struct PRReviewToastBox: View {
    private struct ProgressTaskID: Equatable {
        let id: UUID
        let phase: PRReviewToast.Phase
        let startedAt: ContinuousClock.Instant
    }

    let toast: PRReviewToast
    let model: PRsModel
    /// True once the sending bar has reached `ToastStyle.progressWhileSending`, so the `TimelineView` pauses.
    @State private var reachedSendingCap = false

    private var progressTaskID: ProgressTaskID {
        ProgressTaskID(id: toast.id, phase: toast.phase, startedAt: toast.startedAt)
    }

    var body: some View {
        HStack(spacing: Space.sm) {
            Group {
                if let icon = toast.icon {
                    Image(icon)
                        .foregroundStyle(toast.tone)
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .contentTransition(.symbolEffect(.replace))
            Text(toast.words)
                .font(.appFootnote.weight(.semibold))
                .foregroundStyle(Color.ink)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentTransition(.opacity)
                .accessibilityIdentifier("pr-review-toast-words")
            if case .failed = toast.phase {
                Button("Retry") { model.retryReview() }
                    .buttonStyle(PRButtonStyle(.secondary))
                    .accessibilityIdentifier("pr-review-toast-retry")
                Button("Dismiss", systemImage: AppIcon.close.symbol) { model.dismissReviewToast() }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("pr-review-toast-dismiss")
            }
        }
        .padding(.horizontal, PRStyle.inset)
        .padding(.vertical, Space.sm)
        .overlay(alignment: .bottomLeading) { bar }
        .frame(maxWidth: ToastStyle.maxWidth)
        .background(Color.groundCard)
        .clipShape(.rect(cornerRadius: Radius.md, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                .strokeBorder(Color.line, lineWidth: PRStyle.hairline)
        }
        .shadow(color: .black.opacity(ToastStyle.shadowOpacity), radius: ToastStyle.shadowRadius, y: ToastStyle.shadowY)
        .padding(.horizontal, Space.lg)
        .padding(.top, Space.xs)
        .animation(AppMotion.swap, value: toast.phase)
        .task(id: progressTaskID) { await waitForSendingCap() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pr-review-toast")
        .accessibilityAddTraits(.updatesFrequently)
    }

    /// Along the foot: the tint while it goes, green once it lands; none while it waits or after it failed.
    /// Driven from `toast.startedAt`, so navigating between screens keeps the bar where it is instead of restarting.
    private var bar: some View {
        TimelineView(.animation(paused: toast.phase != .sending || reachedSendingCap)) { _ in
            let sampleTime = reachedSendingCap && toast.phase == .sending
                ? toast.startedAt + ToastStyle.progressDuration
                : model.now()
            let fraction = toast.progress(at: sampleTime)
            GeometryReader { box in
                Rectangle()
                    .fill(toast.phase == .done ? Color.toneGood : Color.accentColor)
                    .frame(width: box.size.width * fraction)
            }
        }
        .frame(height: ToastStyle.progressHeight)
        .opacity(toast.showsProgress ? 1 : 0)
        .accessibilityHidden(true)
    }

    private func waitForSendingCap() async {
        let remaining = toast.remainingProgressDuration(at: model.now())
        guard remaining > .zero else {
            reachedSendingCap = toast.phase == .sending
            return
        }
        reachedSendingCap = false
        try? await Task.sleep(for: remaining)
        guard !Task.isCancelled else {
            return
        }
        reachedSendingCap = true
    }
}
