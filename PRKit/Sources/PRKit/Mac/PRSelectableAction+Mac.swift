#if os(macOS)
    import AppKit
    import SwiftUI

    /// Observe the row's clicks without taking the mouse away from SwiftUI's text selection. A single
    /// click is only unambiguous once AppKit's double-click interval has elapsed.
    struct PRRowClickObserver: NSViewRepresentable {
        let view: RowView
        let action: () -> Void

        func makeNSView(context _: Context) -> RowView {
            view
        }

        func updateNSView(_ view: RowView, context _: Context) {
            view.action = action
        }

        static func dismantleNSView(_ view: RowView, coordinator _: ()) {
            view.stopMonitoring()
        }

        final class RowView: NSView {
            var action: (() -> Void)?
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

            /// Use AppKit's key view loop so focusing a row does not scroll the SwiftUI page.
            override var acceptsFirstResponder: Bool {
                !isHiddenOrHasHiddenAncestor
            }

            override var focusRingMaskBounds: NSRect {
                bounds
            }

            override func drawFocusRingMask() {
                NSBezierPath(rect: bounds).fill()
            }

            override func keyDown(with event: NSEvent) {
                let key = event.charactersIgnoringModifiers
                guard event.modifierFlags.isDisjoint(with: [.shift, .command, .option, .control]),
                      key == " " || key == "\r" || key == "\u{3}"
                else {
                    super.keyDown(with: event)
                    return
                }
                if !event.isARepeat {
                    action?()
                }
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

            /// Only a tap delivered to this SwiftUI label may activate it. AppKit's view
            /// bounds alone can overlap another control, such as the chat bar over a scroller.
            func tap() {
                guard pressed, canActivate else {
                    return
                }
                pressed = false
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.window?.isKeyWindow == true, !self.isHiddenOrHasHiddenAncestor else {
                        return
                    }
                    self.window?.makeFirstResponder(self)
                    self.action?()
                }
                pending = work
                DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: work)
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
                    if !inside {
                        pressed = false
                    }
                default:
                    break
                }
            }
        }
    }
#endif
