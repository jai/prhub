import Foundation
import PRKitDesign
import SwiftUI

extension View {
    /// The review's toast on each screen of a PR stack, the list's included: just under the nav bar, never over it, so
    /// Back stays in reach while a review goes (Jai's feedback, build 305). It takes its own place at the top of the
    /// safe area, as in the list, so the page moves down under it: an overlay covered the PR's title on an iPad
    /// (jai/prhub#230). With no toast it takes no room.
    func reviewToast(_ model: PRsModel, isVisible: Bool = true, isPrimaryHost: Bool = true) -> some View {
        safeAreaInset(edge: .top, spacing: 0) {
            PRReviewToastView(model: model, isVisible: isVisible, isPrimaryHost: isPrimaryHost)
        }
        .overlay(alignment: .bottomLeading) { PRInputProbeLabel() }
    }
}

/// The review's toast at the top of the screen, under the nav bar, with whatever is open moved down under it: it slides
/// down from under the bar, shows activity while awaiting GitHub, and marks success with a green bar before sliding
/// away. A failure stays with the reason, Retry and a way to put it away.
struct PRReviewToastView: View {
    let model: PRsModel
    let isVisible: Bool
    let isPrimaryHost: Bool
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            if isVisible, let toast = model.reviewToast {
                PRReviewToastBox(toast: toast, model: model)
                    .id(toast.id)
                    .transition(.offset(y: -ToastStyle.travel).combined(with: .opacity))
            }
        }
        .animation(AppMotion.fold, value: model.reviewToast?.id)
        .sensoryFeedback(trigger: model.reviewToast?.phase) { _, phase in
            guard isPrimaryHost else {
                return nil
            }
            return switch phase {
            case .done: .success
            case .failed: .error
            default: nil
            }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if isPrimaryHost {
                model.reviewScenePhaseChanged(phase)
            }
        }
    }
}

/// One toast: its status, words, buttons and submission bar.
private struct PRReviewToastBox: View {
    let toast: PRReviewToast
    let model: PRsModel

    var body: some View {
        HStack(spacing: Space.sm) {
            Image(toast.icon ?? .done)
                .foregroundStyle(toast.tone)
                .opacity(toast.icon == nil ? 0 : 1)
                .contentTransition(.symbolEffect(.replace))
                .accessibilityHidden(true)
            Text(toast.words)
                .font(.appFootnote.weight(.semibold))
                .foregroundStyle(Color.ink)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentTransition(.opacity)
                .accessibilityIdentifier("pr-review-toast-words")
            if model.samples?.countReviewSubmissions == true {
                Text(verbatim: "\(model.reviewControl.fixtureSubmissions)")
                    .accessibilityIdentifier("pr-fixture-review-submissions")
            }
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
            if toast.phase == .sending {
                ProgressView()
                    .progressViewStyle(PRReviewActivityBarStyle())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Submission in progress")
                    .accessibilityIdentifier("pr-review-toast-pending-bar")
            } else if toast.showsConfirmationBar {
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

/// A segment moves along the track without representing how much work GitHub has completed.
struct PRReviewActivityBarStyle: ProgressViewStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration _: Configuration) -> some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            GeometryReader { track in
                let segment = Self.segment(
                    trackWidth: track.size.width, time: context.date.timeIntervalSinceReferenceDate,
                    reduceMotion: reduceMotion
                )
                Color.line.overlay(alignment: .leading) {
                    Rectangle()
                        .fill(Color.accentColor)
                        .frame(width: segment.width)
                        .offset(x: segment.offset)
                }
            }
        }
        .frame(height: ToastStyle.progressHeight)
    }

    nonisolated static func segment(
        trackWidth: CGFloat, time: TimeInterval, reduceMotion: Bool
    ) -> (width: CGFloat, offset: CGFloat) {
        let width = trackWidth * 0.3
        let period = 1.6
        let phase = time.truncatingRemainder(dividingBy: period) / period
        let position = reduceMotion ? 0.5 : (1 - cos(phase * 2 * .pi)) / 2
        return (width, (trackWidth - width) * position)
    }
}
