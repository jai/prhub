#if os(macOS)
    import AppKit
    import SwiftUI

    /// Observe the row's clicks without taking the mouse away from SwiftUI's text selection. A single
    /// click is only unambiguous once AppKit's double-click interval has elapsed.
    struct PRRowClickObserver: NSViewRepresentable {
        let focused: Bool
        let action: () -> Void

        func makeNSView(context _: Context) -> RowView {
            RowView()
        }

        func updateNSView(_ view: RowView, context _: Context) {
            view.focused = focused
            view.action = action
        }

        static func dismantleNSView(_ view: RowView, coordinator _: ()) {
            view.stopMonitoring()
        }

        final class RowView: NSView {
            var action: (() -> Void)?
            var focused = false
            private var monitor: Any?
            private(set) var pending: DispatchWorkItem?
            private var pressed = false
            private var canActivate = false
            private var selecting = false

            private var hasTextSelection: Bool {
                guard let editor = window?.firstResponder as? NSTextView, editor.selectedRange().length > 0 else {
                    return false
                }
                return bounds.intersects(convert(editor.bounds, from: editor))
            }

            override func hitTest(_: NSPoint) -> NSView? {
                nil
            }

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                stopMonitoring()
                guard window != nil else {
                    return
                }
                monitor = NSEvent.addLocalMonitorForEvents(
                    matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .keyDown]
                ) { [weak self] event in
                    guard let self, event.window === self.window else {
                        return event
                    }
                    // Return can be claimed by the window's default button before SwiftUI sees it.
                    if self.focused, event.type == .keyDown, event.charactersIgnoringModifiers == "\r",
                       event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty
                    {
                        self.pending?.cancel()
                        if !event.isARepeat {
                            self.action?()
                        }
                        return nil
                    }
                    self.observe(event)
                    return event
                }
            }

            func stopMonitoring() {
                if let monitor {
                    NSEvent.removeMonitor(monitor)
                    self.monitor = nil
                }
                pending?.cancel()
                pressed = false
                selecting = false
            }

            private func observe(_ event: NSEvent) {
                let point = convert(event.locationInWindow, from: nil)
                let inside = !isHiddenOrHasHiddenAncestor && visibleRect.contains(point)
                handle(event, inside: inside)
            }

            func handle(_ event: NSEvent, inside: Bool) {
                if event.type == .keyDown {
                    pending?.cancel()
                    if event.charactersIgnoringModifiers == "\u{1b}" {
                        selecting = false
                    }
                    return
                }
                switch event.type {
                case .leftMouseDown:
                    pending?.cancel()
                    pending = nil
                    let modifiers = event.modifierFlags.intersection([.shift, .control, .option, .command])
                    let extendsSelection = event.clickCount > 1 || modifiers.contains(.shift)
                    // SwiftUI can keep the selection inside its hosting view, without a field editor.
                    // Remember selection gestures until a click clears them, even in that case.
                    let clearing = selecting || (inside && hasTextSelection)
                    pressed = inside
                    canActivate = !clearing && !extendsSelection && modifiers.isEmpty
                    selecting = inside && extendsSelection
                case .leftMouseDragged:
                    if pressed {
                        selecting = true
                        pressed = false
                    }
                case .leftMouseUp:
                    guard pressed else {
                        return
                    }
                    pressed = false
                    guard inside, canActivate else {
                        return
                    }
                    let work = DispatchWorkItem { [weak self] in
                        guard let self, self.window?.isKeyWindow == true, !self.isHiddenOrHasHiddenAncestor else {
                            return
                        }
                        self.action?()
                    }
                    pending = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: work)
                default:
                    break
                }
            }
        }
    }
#endif
