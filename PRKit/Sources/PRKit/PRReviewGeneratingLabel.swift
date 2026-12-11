import PRKitDesign
import SwiftUI

/// One indicator for the card's pending sections. Only the small, glyph-masked overlay is animated.
struct PRReviewGeneratingLabel: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.scenePhase) private var scenePhase
    @State private var isVisible = false

    var body: some View {
        label
            .foregroundStyle(Color.inkQuiet)
            .overlay {
                if isVisible, !reduceMotion, scenePhase == .active {
                    sweep.mask { label }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .onScrollVisibilityChange(threshold: 0.01) { isVisible = $0 }
            .accessibilityIdentifier("pr-review-generating")
    }

    private var label: some View {
        Text("Generating review details…")
            .font(.appSubheadline.weight(.semibold))
    }

    private var sweep: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let bandWidth = width / 3
            let direction: CGFloat = layoutDirection == .leftToRight ? 1 : -1
            LinearGradient(colors: [.clear, .ink, .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: bandWidth)
                .keyframeAnimator(initialValue: CGFloat.zero) { band, position in
                    band.offset(x: direction * (width + bandWidth) * (position - 0.5))
                } keyframes: { _ in
                    KeyframeTrack {
                        MoveKeyframe(CGFloat.zero)
                        LinearKeyframe(CGFloat(1), duration: 2)
                        LinearKeyframe(CGFloat(1), duration: 0.8)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
