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
/// bar, spins while awaiting GitHub, and marks success with a green bar before sliding away. A failure stays, with
/// the reason, Retry and a way to put it away.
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

/// One toast: its status, words, buttons and confirmation bar.
private struct PRReviewToastBox: View {
    let toast: PRReviewToast
    let model: PRsModel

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
        .overlay(alignment: .bottom) {
            if toast.showsProgress {
                Color.toneGood
                    .frame(height: ToastStyle.progressHeight)
                    .accessibilityHidden(true)
            }
        }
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
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pr-review-toast")
        .accessibilityAddTraits(.updatesFrequently)
    }
}
