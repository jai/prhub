#if os(macOS)
    import AppKit
    import Foundation
    @testable import PRKit
    import PRKitCore
    import SwiftUI
    import Testing

    /// A PR row as VoiceOver and a UI test find it: one element with the id `list-pr-row`, whose label starts with the
    /// state in words and the whole reference, then says what the row shows.
    @MainActor
    struct PRRowSpokenLabelTests {
        private static let now = Date(timeIntervalSince1970: 1_800_000_000)

        @Test(arguments: [
            (PullRequestStatus.State.open, "Open"), (.draft, "Draft"), (.merged, "Merged"), (.closed, "Closed"),
        ])
        func theRowStartsWithItsStateAndReference(state: PullRequestStatus.State, word: String) throws {
            let status = PullRequestStatus(
                repo: "acme/api", number: 88, url: "https://github.com/acme/api/pull/88",
                title: "Rate-limit the password reset endpoint", state: state, checks: .passing, merge: .clean,
                review: .required
            )
            let item = PRListItem(pullRequests: [PRListPullRequest(status: status, author: "hubot", found: true)])
            let host = NSHostingView(
                rootView: PrListBlock(item: item, id: "88", sentAt: Self.now, now: Self.now, folds: FoldSet())
                    .environment(\.loadsAuthorAvatars, false)
                    .frame(width: 400)
            )
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.borderless],
                backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.close() }
            host.layoutSubtreeIfNeeded()
            // SwiftUI builds the elements only for an app that assistive software has asked for them.
            Self.setAssistiveAccess(true)
            defer { Self.setAssistiveAccess(false) }
            var rows: [NSObject] = []
            let deadline = Date(timeIntervalSinceNow: 5)
            while rows.isEmpty, Date() < deadline {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
                rows = Self.elements(in: host).filter { Self.text("accessibilityIdentifier", of: $0) == "list-pr-row" }
            }
            #expect(rows.count == 1)
            let label = try #require(rows.first.flatMap { Self.text("accessibilityLabel", of: $0) })
            #expect(label.hasPrefix("\(word), acme/api#88, "), "\(label)")
            #expect(label.contains("Rate-limit the password reset endpoint"), "\(label)")
            #expect(label.components(separatedBy: word).count == 2, "the state is said once: \(label)")
        }

        private static func setAssistiveAccess(_ isOn: Bool) {
            _ = NSApplication.shared.perform(
                NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: isOn, with: "AXEnhancedUserInterface"
            )
        }

        /// SwiftUI's own elements answer the accessibility methods without declaring `NSAccessibilityProtocol`.
        private static func elements(in element: NSObject) -> [NSObject] {
            let children = read("accessibilityChildren", of: element) as? [NSObject] ?? []
            return children.flatMap { [$0] + elements(in: $0) }
        }

        private static func text(_ name: String, of element: NSObject) -> String? {
            read(name, of: element) as? String
        }

        private static func read(_ name: String, of element: NSObject) -> Any? {
            let selector = NSSelectorFromString(name)
            return element.responds(to: selector) ? element.perform(selector)?.takeUnretainedValue() : nil
        }
    }
#endif
