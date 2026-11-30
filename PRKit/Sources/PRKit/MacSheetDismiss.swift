import CoreGraphics
import SwiftUI
#if os(macOS)
    import AppKit
#endif

/// Decides whether a pointer click on macOS landed on a modal sheet's parent backdrop outside the sheet itself, so the
/// sheet can dismiss cleanly instead of beeping or swallowing the click.
enum MacSheetOutsideClickPolicy {
    static func shouldDismiss(
        targetsOwnerWindow: Bool,
        isInsideSheetWindow: Bool,
        hasAttachedChildSheet: Bool,
        ownerFrameInScreen: CGRect,
        sheetFrameInScreen: CGRect,
        clickPointInScreen: CGPoint
    ) -> Bool {
        targetsOwnerWindow
            && !isInsideSheetWindow
            && !hasAttachedChildSheet
            && ownerFrameInScreen.contains(clickPointInScreen)
            && !sheetFrameInScreen.contains(clickPointInScreen)
    }
}

#if os(macOS)
    extension View {
        /// Dismisses a macOS sheet when the user clicks on its dimmed parent window outside the sheet dialog.
        func macDismissOnOutsideClick(_ dismiss: @escaping () -> Void) -> some View {
            background {
                MacSheetOutsideClickBridge(dismiss: dismiss)
            }
        }
    }

    private struct MacSheetOutsideClickBridge: NSViewRepresentable {
        let dismiss: () -> Void

        func makeNSView(context _: Context) -> MacSheetOutsideClickHostView {
            MacSheetOutsideClickHostView(dismiss: dismiss)
        }

        func updateNSView(_ nsView: MacSheetOutsideClickHostView, context _: Context) {
            nsView.onDismiss = dismiss
        }

        static func dismantleNSView(_ nsView: MacSheetOutsideClickHostView, coordinator _: ()) {
            nsView.stopMonitoring()
        }
    }

    @MainActor
    private final class MacSheetOutsideClickHostView: NSView {
        var onDismiss: () -> Void
        private var monitor: Any?

        init(dismiss: @escaping () -> Void) {
            onDismiss = dismiss
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("not used from a storyboard")
        }

        override func hitTest(_: NSPoint) -> NSView? {
            nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                startMonitoring()
            } else {
                stopMonitoring()
            }
        }

        func startMonitoring() {
            guard monitor == nil else {
                return
            }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
                self?.handle(event) ?? event
            }
        }

        func stopMonitoring() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            guard let sheetWindow = window,
                  let ownerWindow = sheetWindow.sheetParent ?? sheetWindow.parent
            else {
                return event
            }
            let targetsOwner = event.window === ownerWindow || event.window?.parent === ownerWindow
            let clickInScreen = event.window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
            guard MacSheetOutsideClickPolicy.shouldDismiss(
                targetsOwnerWindow: targetsOwner,
                isInsideSheetWindow: event.window === sheetWindow,
                hasAttachedChildSheet: sheetWindow.attachedSheet != nil,
                ownerFrameInScreen: ownerWindow.frame,
                sheetFrameInScreen: sheetWindow.frame,
                clickPointInScreen: clickInScreen
            ) else {
                return event
            }
            onDismiss()
            return nil
        }
    }
#endif
