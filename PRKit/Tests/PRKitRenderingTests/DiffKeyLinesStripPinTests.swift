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
