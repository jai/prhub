@testable import PRKit
import Testing

/// A tab that comes back on the Mac opens what it was left with, but never over what a link opened since.
struct LeftOpenPathTests {
    /// Each step `TabStack` or a link can take between leaving a tab and seeing it again.
    private enum Step {
        case link(String), appear, nextTurn
    }

    /// Runs the steps as `TabStack` does, on a tab that was left with `left` open.
    private func path(leftWith left: [String], stackCleared: Bool = false, then steps: [Step]) -> [String] {
        var path = left
        var leftOpen = LeftOpenPath<[String]>()
        var reopening: [String]?
        leftOpen.leave(path)
        if stackCleared {
            path = []
        }
        for step in steps {
            switch step {
            case let .link(page):
                path = [page]
            case .appear:
                reopening = leftOpen.comeBack(to: path, empty: [])
                if reopening != nil {
                    path = []
                }
            case .nextTurn:
                if let open = reopening {
                    path = LeftOpenPath.reopened(open, over: path, empty: [])
                }
            }
        }
        return path
    }

    @Test(arguments: [false, true])
    func aTabComesBackWithWhatItHadOpen(stackCleared: Bool) {
        #expect(path(leftWith: ["A"], stackCleared: stackCleared, then: [.appear, .nextTurn]) == ["A"])
    }

    @Test(arguments: [false, true])
    func aLinkBeforeTheTabIsBackWins(stackCleared: Bool) {
        #expect(path(leftWith: ["A"], stackCleared: stackCleared, then: [.link("B"), .appear, .nextTurn]) == ["B"])
    }

    @Test(arguments: [false, true])
    func aLinkWhileTheStackIsEmptiedWins(stackCleared: Bool) {
        #expect(path(leftWith: ["A"], stackCleared: stackCleared, then: [.appear, .link("B"), .nextTurn]) == ["B"])
    }

    @Test func aLinkAfterTheTabIsBackWins() {
        #expect(path(leftWith: ["A"], then: [.appear, .nextTurn, .link("B")]) == ["B"])
    }

    @Test func aLinkToATabLeftAtItsListOpens() {
        #expect(path(leftWith: [], then: [.link("B"), .appear, .nextTurn]) == ["B"])
    }

    @Test func aTabThatNeverWentReopensNothing() {
        var leftOpen = LeftOpenPath<[String]>()
        #expect(leftOpen.comeBack(to: ["A"], empty: []) == nil)
        leftOpen.leave([])
        #expect(leftOpen.comeBack(to: [], empty: []) == nil)
    }
}
