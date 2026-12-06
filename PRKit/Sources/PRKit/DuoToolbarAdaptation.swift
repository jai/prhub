import PRKitCore
import SwiftUI

public extension EnvironmentValues {
    /// Mirrors SwiftUI's `toolbarVerticalEdge` (iOS 27.1+) as a platform-neutral `HandednessEdge?` so views
    /// compiling against iOS 26+ can adapt cleanly to iPhone Duo vertical toolbar rails.
    @Entry var duoVerticalToolbarEdge: HandednessEdge?

    /// Calibrated outer-display / tight-canvas viewport density measured by container screens.
    @Entry var compactViewport: PRCompactViewport = .standard
}

public extension View {
    /// Observes the system's `toolbarVerticalEdge` when running on iOS 27.1+ and publishes it into
    /// `\.duoVerticalToolbarEdge`. On macOS and earlier iOS versions the value stays `nil`.
    @ViewBuilder func observingDuoVerticalToolbarEdge() -> some View {
        #if os(iOS)
            if #available(iOS 27.1, *) {
                modifier(DuoVerticalToolbarEdgeObserver())
            } else {
                self
            }
        #else
            self
        #endif
    }

    /// Measures the container's physical size alongside `\.duoVerticalToolbarEdge` and publishes a calibrated
    /// `PRCompactViewport` into `\.compactViewport` so cards, headers, and action bars adapt cleanly to `~300×523pt`
    /// outer displays without altering tall iPhones (`>= 375×667pt`) or iPad.
    func measuringCompactViewport() -> some View {
        modifier(CompactViewportObserver())
    }

    /// Switches the navigation title to inline on short outer displays (`<= 600pt` tall) to reclaim vertical space
    /// above the fold while preserving `.automatic` (large) titles on standard tall iPhones and iPads.
    @ViewBuilder func shortVerticalNavigationTitle(_ isShort: Bool) -> some View {
        #if os(iOS)
            navigationBarTitleDisplayMode(isShort ? .inline : .automatic)
        #else
            self
        #endif
    }

    /// Tells iPhone Duo vertical rails to keep task-critical toolbar actions visible ahead of tab-bar items.
    @ViewBuilder func duoPrefersToolbarItems() -> some View {
        #if os(iOS)
            if #available(iOS 27.1, *) {
                toolbarVerticalCompressionBehavior(.prefersToolbarItems)
            } else {
                self
            }
        #else
            self
        #endif
    }
}

private struct CompactViewportObserver: ViewModifier {
    @Environment(\.duoVerticalToolbarEdge) private var verticalToolbarEdge
    @State private var measuredSize: CGSize = .zero

    private var viewport: PRCompactViewport {
        PRCompactViewport.measure(
            width: measuredSize.width,
            height: measuredSize.height,
            verticalToolbarEdge: verticalToolbarEdge
        )
    }

    func body(content: Content) -> some View {
        content
            .environment(\.compactViewport, viewport)
            .onGeometryChange(for: CGSize.self) { proxy in
                proxy.size
            } action: { nextSize in
                if measuredSize != nextSize {
                    measuredSize = nextSize
                }
            }
    }
}

#if os(iOS)
    @available(iOS 27.1, *)
    private struct DuoVerticalToolbarEdgeObserver: ViewModifier {
        @Environment(\.toolbarVerticalEdge) private var toolbarVerticalEdge
        @Environment(\.duoVerticalToolbarEdge) private var inheritedEdge
        @State private var observedSystemEdge = false

        private var mappedEdge: HandednessEdge? {
            switch toolbarVerticalEdge {
            case .leading: .leading
            case .trailing: .trailing
            case nil: observedSystemEdge ? nil : inheritedEdge
            }
        }

        func body(content: Content) -> some View {
            content
                .environment(\.duoVerticalToolbarEdge, mappedEdge)
                .onChange(of: toolbarVerticalEdge, initial: true) { _, edge in
                    if edge != nil {
                        observedSystemEdge = true
                    }
                }
        }
    }
#endif

extension ToolbarContent {
    /// Marks high-frequency toolbar actions to collapse last when a compact or vertical rail runs low on space.
    @ToolbarContentBuilder func duoHighPriority() -> some ToolbarContent {
        if #available(iOS 27.0, macOS 26.1, *) {
            visibilityPriority(.high)
        } else {
            self
        }
    }

    /// Marks secondary quick-switch actions to collapse into the system overflow menu first on tight vertical rails.
    @ToolbarContentBuilder func duoLowPriority() -> some ToolbarContent {
        if #available(iOS 27.0, macOS 26.1, *) {
            visibilityPriority(.low)
        } else {
            self
        }
    }
}
