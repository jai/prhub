#if os(macOS)
    import AppKit
    import SwiftUI

    /// The Markdown text view handles selection, including drags. Reserve only secondary clicks for
    /// the answer's own menu so its Copy action always gets the entire message, including Markdown.
    struct PRAskMessageMenu: NSViewRepresentable {
        let copy: () -> Void
        let stop: () -> Void

        func makeNSView(context _: Context) -> MenuView {
            MenuView(frame: .zero)
        }

        func updateNSView(_ view: MenuView, context _: Context) {
            view.copyMessage = copy
            view.stopSelection = stop
        }

        final class MenuView: NSView {
            var copyMessage: (() -> Void)?
            var stopSelection: (() -> Void)?

            override func hitTest(_ point: NSPoint) -> NSView? {
                guard let event = NSApp.currentEvent else { return nil }
                let controlClick = event.type == .leftMouseDown && event.modifierFlags.contains(.control)
                guard event.type == .rightMouseDown || controlClick else { return nil }
                return super.hitTest(point)
            }

            override func menu(for _: NSEvent) -> NSMenu? {
                let menu = NSMenu()
                menu.addItem(withTitle: "Copy", action: #selector(copyAll), keyEquivalent: "").target = self
                menu.addItem(withTitle: "Stop Selecting", action: #selector(stopSelecting), keyEquivalent: "").target = self
                return menu
            }

            @objc private func copyAll() {
                copyMessage?()
            }

            @objc private func stopSelecting() {
                stopSelection?()
            }
        }
    }
#endif
