import Foundation
@testable import PRKit
import SwiftUI
import Testing

#if os(iOS)
    import UIKit

    /// The key lines strip on a phone or an iPad is pinned by the table with the file header, right above it
    /// (DESIGN.md, The key lines strip): the pinned layout keeps the strip's room in the top inset, the header takes no
    /// reach under it, and with the bars gone the strip's fill reaches behind the clock and takes a touch there, so no
    /// hidden line gets it (jai/prhub#212). `PRKitKeyLinesStripUITests` shows the same on a Simulator's screen.
    @MainActor
    struct DiffKeyLinesStripPinTests {
        private static let strip: CGFloat = 44
        private static let clock: CGFloat = 62
        private static let bars: CGFloat = 116

        private func container() -> DiffTableContainer {
            let body = (1 ... 40).map { "+line \($0)\n" }.joined()
            let document = DiffDocument(data: Data("diff --git a/a b/a\n--- /dev/null\n+++ b/a\n@@ -0,0 +1,40 @@\n\(body)".utf8))
            let actions = DiffActions(
                folds: FoldSet(), setViewed: { _, _ in }, openURL: OpenURLAction { _ in .handled },
                text: { _ in .constant("") }, replyText: { _ in .constant(nil) }, compose: { _ in },
                closeNote: {}, isReviewed: { _ in false }, setReviewed: { _, _ in }, explain: nil, setBarsHidden: { _ in },
                setKeyboardUp: { _ in }, pending: .none, reply: { _, _ in }, setResolved: { _, _ in },
                showsFileOnTop: { _ in }
            )
            let container = DiffTableContainer(
                document: document, rows: DiffRows(document: document, threads: []), viewed: [],
                font: DiffFont(face: .menlo, size: 12), onContent: {}, actions: actions
            )
            container.frame = CGRect(x: 0, y: 0, width: 402, height: 800)
            container.update(strip: AnyView(Color.clear.frame(height: Self.strip)))
            return container
        }

        @Test func theStripSitsRightAboveThePinnedHeaderWithTheBarsShown() {
            let container = container()
            container.update(proposedTopInset: Self.bars, headerReachesTop: false)
            container.layoutIfNeeded()
            let layout = container.pinnedLayout
            #expect(layout.stripHeight == Self.strip)
            #expect(layout.stripTop == Self.bars, "under the bars")
            #expect(container.table.contentInset.top == Self.bars + Self.strip, "the header pins under the strip")
            #expect(layout.reach == 0 && layout.stripReach == 0)
            #expect(container.pinnedStrip.reach.isHidden)
        }

        @Test func withTheBarsGoneTheStripsFillTakesATouchBehindTheClock() throws {
            let container = container()
            container.update(proposedTopInset: Self.clock, headerReachesTop: true)
            container.layoutIfNeeded()
            let layout = container.pinnedLayout
            #expect(layout.stripTop == Self.clock, "up under the clock")
            #expect(layout.reach == 0, "the header does not reach under the strip")
            #expect(layout.stripReach == Self.clock, "the strip's fill does")
            let behindTheClock = CGPoint(x: 100, y: Self.clock / 2)
            let hit = try #require(container.hitTest(behindTheClock, with: nil))
            #expect(hit === container.pinnedStrip.reach, "the fill takes the touch, not a line nobody sees: \(hit)")
        }

        /// The real strip, pills enough to scroll sideways, in a window so SwiftUI builds its scroll view.
        private func containerWithPills() -> (DiffTableContainer, UIWindow) {
            let container = container()
            let items = (1 ... 8).map {
                PRKeyLines.Item(path: "src/checkout/File\($0).tsx", line: $0, side: "RIGHT", kind: "risk", why: "why")
            }
            let strip = PRKeyLinesStrip(items: items, selected: nil, isReviewed: { _ in false }, show: { _ in })
            container.update(strip: AnyView(strip))
            let window = UIWindow(frame: container.frame)
            window.addSubview(container)
            window.isHidden = false
            container.update(proposedTopInset: Self.bars, headerReachesTop: false)
            container.layoutIfNeeded()
            container.pinnedStrip.host?.view.layoutIfNeeded()
            return (container, window)
        }

        private func scrollViews(in view: UIView) -> [UIScrollView] {
            ((view as? UIScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews)
        }

        /// UIKit scrolls to the top on the status bar's tap only when one scroll view on screen asks: the table, and not
        /// the strip's sideways pills (jai/prhub#214 review, M3).
        @Test func withTheStripShownTheTableAloneTakesTheStatusBarsTap() {
            let (container, window) = containerWithPills()
            let all = scrollViews(in: container)
            #expect(all.count >= 3, "the container, the table and the strip's pills: \(all.map { type(of: $0) })")
            let asking = all.filter(\.scrollsToTop)
            #expect(asking.count == 1 && asking.first === container.table, "asking: \(asking.map { type(of: $0) })")
            window.isHidden = true
        }

        /// VoiceOver reaches the strip before the diff's rows, as it is drawn: above them (jai/prhub#214 review, M4).
        @Test func voiceOverReachesTheStripBeforeTheDiff() throws {
            let (container, window) = containerWithPills()
            let order = try #require(container.accessibilityElements as? [UIView])
            let host = try #require(container.pinnedStrip.host?.view)
            #expect(order.first === host, "the strip first")
            #expect(order.contains { $0 === container.table }, "then the table")
            container.update(strip: nil)
            #expect(container.accessibilityElements == nil, "no strip: the container's own order")
            window.isHidden = true
        }

        @Test func noStripGivesItsRoomBack() {
            let container = container()
            container.update(proposedTopInset: Self.bars, headerReachesTop: false)
            container.layoutIfNeeded()
            container.update(strip: nil)
            container.layoutIfNeeded()
            #expect(container.pinnedLayout.stripHeight == 0)
            #expect(container.table.contentInset.top == Self.bars)
            #expect(container.pinnedStrip.host == nil && container.pinnedStrip.reach.superview == nil)
        }
    }
#endif
