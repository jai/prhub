import PRKitCore
import PRKitDesign
import SwiftUI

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
    @Environment(\.scenePhase) private var scenePhase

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
        .onChange(of: scenePhase, initial: true) { _, phase in
            model.reviewScenePhaseChanged(phase)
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
