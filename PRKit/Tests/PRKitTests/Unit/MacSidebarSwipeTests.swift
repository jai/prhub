import CoreGraphics
@testable import PRKit
import Testing

struct MacSidebarSwipeTests {
    @Test func physicalFingerDeltaNormalizesNaturalAndTraditionalScrolling() {
        #expect(MacSidebarSwipeTracker.physicalFingerDeltaX(scrollingDeltaX: 20, isDirectionInverted: true) == 20)
        #expect(MacSidebarSwipeTracker.physicalFingerDeltaX(scrollingDeltaX: -20, isDirectionInverted: true) == -20)
        #expect(MacSidebarSwipeTracker.physicalFingerDeltaX(scrollingDeltaX: -20, isDirectionInverted: false) == 20)
        #expect(MacSidebarSwipeTracker.physicalFingerDeltaX(scrollingDeltaX: 20, isDirectionInverted: false) == -20)
    }

    @Test func swipingRightClosesOpenSidebarOncePerGesture() {
        var tracker = MacSidebarSwipeTracker()
        #expect(tracker.handle(phase: .began, fingerDeltaX: 0, fingerDeltaY: 0, isPanelOpen: true, scrollRoom: .none) == nil)
        #expect(tracker.handle(phase: .changed, fingerDeltaX: 30, fingerDeltaY: 2, isPanelOpen: true, scrollRoom: .none) == nil)
        #expect(tracker.handle(phase: .changed, fingerDeltaX: 30, fingerDeltaY: 2, isPanelOpen: true, scrollRoom: .none) == .close)
        #expect(
            tracker.handle(phase: .changed, fingerDeltaX: 40, fingerDeltaY: 0, isPanelOpen: true, scrollRoom: .none) == nil,
            "at most once per gesture"
        )
        #expect(tracker.handle(phase: .ended, fingerDeltaX: 0, fingerDeltaY: 0, isPanelOpen: false, scrollRoom: .none) == nil)
    }

    @Test func swipingLeftOpensClosedSidebar() {
        var tracker = MacSidebarSwipeTracker()
        #expect(tracker.handle(phase: .began, fingerDeltaX: 0, fingerDeltaY: 0, isPanelOpen: false, scrollRoom: .none) == nil)
        #expect(tracker.handle(phase: .changed, fingerDeltaX: -25, fingerDeltaY: 1, isPanelOpen: false, scrollRoom: .none) == nil)
        #expect(tracker.handle(phase: .changed, fingerDeltaX: -35, fingerDeltaY: 1, isPanelOpen: false, scrollRoom: .none) == .open)
    }

    @Test func verticalScrollingNeverTriggersSidebarSwipe() {
        var tracker = MacSidebarSwipeTracker()
        _ = tracker.handle(phase: .began, fingerDeltaX: 0, fingerDeltaY: 0, isPanelOpen: true, scrollRoom: .none)
        _ = tracker.handle(phase: .changed, fingerDeltaX: 2, fingerDeltaY: 16, isPanelOpen: true, scrollRoom: .none)
        #expect(tracker.isVertical)
        #expect(tracker.handle(phase: .changed, fingerDeltaX: 80, fingerDeltaY: 0, isPanelOpen: true, scrollRoom: .none) == nil)
    }

    @Test func horizontalDiffScrollRoomBlocksSwipeForTheEntireGesture() {
        var tracker = MacSidebarSwipeTracker()
        let canScrollRight = MacSidebarSwipeTracker.ScrollRoom(canScrollLeft: false, canScrollRight: true)
        _ = tracker.handle(phase: .began, fingerDeltaX: 0, fingerDeltaY: 0, isPanelOpen: false, scrollRoom: canScrollRight)
        #expect(
            tracker.handle(phase: .changed, fingerDeltaX: -80, fingerDeltaY: 0, isPanelOpen: false, scrollRoom: .none) == nil,
            "a scroll gesture that began with horizontal room does not pop the sidebar open when it hits the edge"
        )
        _ = tracker.handle(phase: .ended, fingerDeltaX: 0, fingerDeltaY: 0, isPanelOpen: false, scrollRoom: .none)

        // Starting a fresh swipe once already at the right edge opens the sidebar.
        _ = tracker.handle(phase: .began, fingerDeltaX: 0, fingerDeltaY: 0, isPanelOpen: false, scrollRoom: .none)
        #expect(tracker.handle(phase: .changed, fingerDeltaX: -60, fingerDeltaY: 0, isPanelOpen: false, scrollRoom: .none) == .open)
    }

    @Test func discreteSwipeOpensOnLeftAndClosesOnRight() {
        #expect(MacSidebarSwipeTracker.handleDiscreteSwipe(deltaX: 1, isPanelOpen: false) == .open)
        #expect(MacSidebarSwipeTracker.handleDiscreteSwipe(deltaX: 1, isPanelOpen: true) == nil)
        #expect(MacSidebarSwipeTracker.handleDiscreteSwipe(deltaX: -1, isPanelOpen: true) == .close)
        #expect(MacSidebarSwipeTracker.handleDiscreteSwipe(deltaX: -1, isPanelOpen: false) == nil)
    }
}
