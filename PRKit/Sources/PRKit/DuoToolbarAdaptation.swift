import PRKitCore
import SwiftUI

extension EnvironmentValues {
    /// Mirrors SwiftUI's `toolbarVerticalEdge` (iOS 27.1+) as a platform-neutral `HandednessEdge?` so views
    /// compiling against iOS 26+ can adapt cleanly to iPhone Duo vertical toolbar rails.
    @Entry var duoVerticalToolbarEdge: HandednessEdge?
}

extension View {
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

#if os(iOS)
    @available(iOS 27.1, *)
    private struct DuoVerticalToolbarEdgeObserver: ViewModifier {
        @Environment(\.toolbarVerticalEdge) private var toolbarVerticalEdge

        private var mappedEdge: HandednessEdge? {
            switch toolbarVerticalEdge {
            case .leading: .leading
            case .trailing: .trailing
            case nil: nil
            }
        }

        func body(content: Content) -> some View {
            content.environment(\.duoVerticalToolbarEdge, mappedEdge)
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
