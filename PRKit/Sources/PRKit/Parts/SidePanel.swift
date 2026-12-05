import PRKitDesign
import SwiftUI

public extension View {
    /// A panel that slides in from `edge` over the page, which dims under it; a tap on the dim closes it, and a
    /// swipe back toward `edge` carries it with the finger, then lets it go or springs it back (DESIGN.md, Other parts).
    /// Where the screen has room, the diff puts its panel in a column instead (`PRPanelPlacement`).
    /// The panel draws its own ground.
    func sidePanel(
        isPresented: Bool,
        edge: Edge = .trailing,
        close: @escaping () -> Void,
        @ViewBuilder panel: @escaping () -> some View
    ) -> some View {
        modifier(SidePanel(isPresented: isPresented, edge: edge, close: close, panel: panel))
    }
}

private struct SidePanel<Panel: View>: ViewModifier {
    let isPresented: Bool
    let edge: Edge
    let close: () -> Void
    let panel: () -> Panel
    /// How far the finger has carried the panel toward its dismiss edge (always >= 0).
    @State private var dragged: CGFloat = 0
    /// Whether the drag under way is a swipe toward the dismiss edge, decided by its first move; `nil` between drags.
    /// One that starts as scrolling stays scrolling.
    @State private var isSwiping: Bool?

    private static var width: Double {
        PanelStyle.width
    }

    private var isLeading: Bool {
        edge == .leading
    }

    func body(content: Content) -> some View {
        content.overlay {
            if isPresented {
                Color.scrim.opacity(1 - min(dragged / Self.width, 1))
                    .ignoresSafeArea()
                    .transition(.opacity)
                GeometryReader { proxy in
                    let gap = max(proxy.size.width - Self.width, proxy.size.width * 0.14)
                    HStack(spacing: 0) {
                        if !isLeading {
                            scrimGap(width: gap)
                        }
                        panel()
                            .offset(x: isLeading ? -dragged : dragged)
                            // Beside the panel's own scrolling and the rows' buttons, so a swipe that starts on a PR or
                            // ticket still carries it.
                            .simultaneousGesture(swipe(width: proxy.size.width - gap))
                        if isLeading {
                            scrimGap(width: gap)
                        }
                    }
                }
                .transition(.move(edge: edge))
                .onDisappear { dragged = 0 }
            }
        }
    }

    private func scrimGap(width: CGFloat) -> some View {
        Color.clear
            .frame(width: width)
            .contentShape(.rect)
            .onTapGesture(perform: close)
            .accessibilityLabel("Close")
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("side-panel-scrim")
    }

    /// Follows the finger toward `edge`; let go past a third of the panel, or flung, it closes from where it is,
    /// else it springs back.
    private func swipe(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 24)
            .onChanged { drag in
                let directional = isLeading ? -drag.translation.width : drag.translation.width
                let swiping = isSwiping ?? (directional > abs(drag.translation.height))
                isSwiping = swiping
                if swiping {
                    dragged = max(0, directional)
                }
            }
            .onEnded { drag in
                defer { isSwiping = nil }
                guard isSwiping == true else {
                    return
                }
                let predicted = isLeading ? -drag.predictedEndTranslation.width : drag.predictedEndTranslation.width
                if dragged > width / 3 || predicted > width / 2 {
                    close()
                } else {
                    withAnimation(AppMotion.fold) { dragged = 0 }
                }
            }
    }
}
