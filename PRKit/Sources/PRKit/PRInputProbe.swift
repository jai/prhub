import Foundation
import Observation
import PRKitDesign
import SwiftUI
#if os(iOS)
    import UIKit
#endif

/// A UI fixture's record of the review box's keyboard and focus (jai/prhub#230), read by the PRKitIssue230 tests
/// through `pr-fixture-input`. A test that waits for the page to be still sees only where things ended; this counts
/// what happened on the way: each keyboard show and hide (iOS), each gain and loss of focus in a text editor, and the
/// time the keyboard (iOS) or an editor's focus (Mac) stays with no review box open on the PR's page.
/// Only sample PRs launched with `-PRHubCountInput` start it, as a UI test launches them.
@MainActor @Observable
final class PRInputProbe {
    private(set) static var shared: PRInputProbe?

    static func startIfAsked() {
        if shared == nil, ProcessInfo.processInfo.arguments.contains("-PRHubCountInput") {
            shared = PRInputProbe()
        }
    }

    private(set) var keyboardShows = 0
    private(set) var keyboardHides = 0
    private(set) var focusGains = 0
    private(set) var focusLosses = 0
    /// Times the keyboard came up, or an editor took focus, with no review box open.
    private(set) var strayShows = 0
    /// How long the keyboard or focus stayed with no review box open, in all, in milliseconds.
    private(set) var strayMilliseconds = 0
    private var isBoxOpen = false
    private var isInputUp = false
    /// Set while the keyboard or focus is up with no box open; the summary says so as `strayNow=1`.
    private var strayStart: ContinuousClock.Instant?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private init() {
        #if os(iOS)
            let center = NotificationCenter.default
            let watch: (Notification.Name, @escaping @MainActor () -> Void) -> NSObjectProtocol = { name, action in
                center.addObserver(forName: name, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated { action() }
                }
            }
            observers = [
                watch(UIResponder.keyboardWillShowNotification) { [weak self] in self?.keyboard(up: true) },
                watch(UIResponder.keyboardWillHideNotification) { [weak self] in self?.keyboard(up: false) },
                watch(UITextView.textDidBeginEditingNotification) { [weak self] in self?.focus(true) },
                watch(UITextView.textDidEndEditingNotification) { [weak self] in self?.focus(false) },
                watch(UITextField.textDidBeginEditingNotification) { [weak self] in self?.focus(true) },
                watch(UITextField.textDidEndEditingNotification) { [weak self] in self?.focus(false) },
            ]
        #endif
    }

    /// What the test reads, in one line.
    var summary: String {
        "shows=\(keyboardShows) hides=\(keyboardHides) gains=\(focusGains) losses=\(focusLosses) "
            + "strayShows=\(strayShows) strayMs=\(strayMilliseconds) strayNow=\(strayStart == nil ? 0 : 1)"
    }

    /// The PR page's review box opened or closed (`PRDescriptionView.action`).
    func box(open: Bool) {
        isBoxOpen = open
        settle(raised: false)
    }

    /// An editor took or gave up focus. On the Mac, focus is what the keyboard is on iOS.
    func focus(_ focused: Bool) {
        if focused {
            focusGains += 1
        } else {
            focusLosses += 1
        }
        #if os(macOS)
            guard focused != isInputUp else { return }
            isInputUp = focused
            settle(raised: focused)
        #endif
    }

    private func keyboard(up: Bool) {
        if up {
            keyboardShows += 1
        } else {
            keyboardHides += 1
        }
        guard up != isInputUp else { return }
        isInputUp = up
        settle(raised: up)
    }

    private func settle(raised: Bool) {
        let isStray = isInputUp && !isBoxOpen
        if isStray, strayStart == nil {
            strayStart = .now
            if raised {
                strayShows += 1
            }
        } else if !isStray, let start = strayStart {
            strayMilliseconds += Self.milliseconds(ContinuousClock.now - start)
            strayStart = nil
        }
    }

    private static func milliseconds(_ duration: Duration) -> Int {
        let parts = duration.components
        return Int(parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000)
    }
}

/// The probe's line, where a UI test finds it: a point in the corner, read by its value.
struct PRInputProbeLabel: View {
    var body: some View {
        if let probe = PRInputProbe.shared {
            Text(verbatim: probe.summary)
                .font(.appCaption2)
                .frame(width: 1, height: 1)
                .clipped()
                .opacity(0.02)
                .allowsHitTesting(false)
                .accessibilityLabel(Text(verbatim: probe.summary))
                .accessibilityIdentifier("pr-fixture-input")
        }
    }
}
