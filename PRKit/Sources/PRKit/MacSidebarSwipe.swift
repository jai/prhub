import CoreGraphics
import SwiftUI
#if os(macOS)
    import AppKit
#endif

/// Tracks a macOS trackpad horizontal swipe to open or close the diff's trailing sidebar without breaking vertical or
/// horizontal scrolling.
///
/// Physical finger travel (`fingerDeltaX`): positive moves right (hides the trailing sidebar); negative moves left
/// (shows the trailing sidebar). At gesture start, the enclosing scroll view's horizontal scroll room is snapshotted so
/// horizontal diff or picker scrolling is never interrupted, and a single scroll hitting the edge does not trigger the
/// sidebar until the user starts a new swipe from the edge.
struct MacSidebarSwipeTracker: Sendable {
    enum Phase: Equatable, Sendable {
        case began
        case changed
        case ended
        case cancelled
        case other
    }

    enum Action: Equatable, Sendable {
        case open
        case close
    }

    /// Whether the scroll view under the pointer has horizontal overflow left to scroll in each direction.
    struct ScrollRoom: Equatable, Sendable {
        static let none = ScrollRoom(canScrollLeft: false, canScrollRight: false)

        var canScrollLeft: Bool
        var canScrollRight: Bool
    }

    /// Physical horizontal finger travel (points) needed to open or close the sidebar.
    static let threshold: CGFloat = 54
    /// Horizontal travel must exceed vertical travel by this factor to count as a horizontal swipe.
    static let dominanceRatio: CGFloat = 1.6
    /// Vertical travel (points) before a gesture locks as vertical scrolling.
    static let verticalLockDistance: CGFloat = 10

    private(set) var totalX: CGFloat = 0
    private(set) var totalY: CGFloat = 0
    private(set) var isTracking = false
    private(set) var isVertical = false
    private(set) var didTriggerInGesture = false
    private(set) var startScrollRoom = ScrollRoom.none

    /// Converts AppKit's `scrollingDeltaX` to physical finger travel (+ right, - left) regardless of Natural Scrolling.
    static func physicalFingerDeltaX(scrollingDeltaX: CGFloat, isDirectionInverted: Bool) -> CGFloat {
        isDirectionInverted ? scrollingDeltaX : -scrollingDeltaX
    }

    /// Evaluates one precise trackpad scroll event during an active (non-momentum) gesture.
    mutating func handle(
        phase: Phase, fingerDeltaX: CGFloat, fingerDeltaY: CGFloat, isPanelOpen: Bool, scrollRoom: ScrollRoom
    ) -> Action? {
        switch phase {
        case .began:
            begin(scrollRoom: scrollRoom)
            return nil
        case .ended, .cancelled:
            reset()
            return nil
        case .other:
            return nil
        case .changed:
            if !isTracking {
                begin(scrollRoom: scrollRoom)
            }
            guard !didTriggerInGesture, !isVertical else {
                return nil
            }
            totalX += fingerDeltaX
            totalY += abs(fingerDeltaY)
            if totalY >= Self.verticalLockDistance, totalY > abs(totalX) {
                isVertical = true
                return nil
            }
            guard abs(totalX) >= Self.threshold, abs(totalX) >= totalY * Self.dominanceRatio else {
                return nil
            }
            if totalX > 0, isPanelOpen, !startScrollRoom.canScrollLeft {
                didTriggerInGesture = true
                return .close
            }
            if totalX < 0, !isPanelOpen, !startScrollRoom.canScrollRight {
                didTriggerInGesture = true
                return .open
            }
            return nil
        }
    }

    /// Evaluates an AppKit discrete swipe event (`NSEvent.EventType.swipe`, e.g. three-finger swipe).
    /// In AppKit, `deltaX > 0` is swipe left (show trailing sidebar) and `deltaX < 0` is swipe right (hide it).
    static func handleDiscreteSwipe(deltaX: CGFloat, isPanelOpen: Bool) -> Action? {
        if deltaX > 0, !isPanelOpen {
            return .open
        }
        if deltaX < 0, isPanelOpen {
            return .close
        }
        return nil
    }

    private mutating func begin(scrollRoom: ScrollRoom) {
        totalX = 0
        totalY = 0
        isTracking = true
        isVertical = false
        didTriggerInGesture = false
        startScrollRoom = scrollRoom
    }

    private mutating func reset() {
        totalX = 0
        totalY = 0
        isTracking = false
        isVertical = false
        didTriggerInGesture = false
        startScrollRoom = .none
    }
}

#if os(macOS)
    extension View {
        /// Tracks macOS trackpad horizontal swipes over the diff and its sidebar to hide or show the trailing column.
        func macSidebarSwipe(
            isOpen: @escaping () -> Bool, open: @escaping () -> Void, close: @escaping () -> Void
        ) -> some View {
            background {
                MacSidebarSwipeBridge(isOpen: isOpen, open: open, close: close)
            }
        }
    }

    private struct MacSidebarSwipeBridge: NSViewRepresentable {
        let isOpen: () -> Bool
        let open: () -> Void
        let close: () -> Void

        func makeNSView(context _: Context) -> MacSidebarSwipeHostView {
            MacSidebarSwipeHostView(isOpen: isOpen, open: open, close: close)
        }

        func updateNSView(_ nsView: MacSidebarSwipeHostView, context _: Context) {
            nsView.isOpen = isOpen
            nsView.onOpen = open
            nsView.onClose = close
        }

        static func dismantleNSView(_ nsView: MacSidebarSwipeHostView, coordinator _: ()) {
            nsView.stopMonitoring()
        }
    }

    @MainActor
    private final class MacSidebarSwipeHostView: NSView {
        var isOpen: () -> Bool
        var onOpen: () -> Void
        var onClose: () -> Void
        private var tracker = MacSidebarSwipeTracker()
        private var monitor: Any?

        init(isOpen: @escaping () -> Bool, open: @escaping () -> Void, close: @escaping () -> Void) {
            self.isOpen = isOpen
            onOpen = open
            onClose = close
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
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .swipe]) { [weak self] event in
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
            guard let window, event.window === window, !isHiddenOrHasHiddenAncestor, window.attachedSheet == nil else {
                return event
            }
            let local = convert(event.locationInWindow, from: nil)
            guard bounds.contains(local) else {
                return event
            }
            if event.type == .swipe {
                if let action = MacSidebarSwipeTracker.handleDiscreteSwipe(deltaX: event.deltaX, isPanelOpen: isOpen()) {
                    apply(action)
                    return nil
                }
                return event
            }
            guard event.type == .scrollWheel, event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty else {
                return event
            }
            let phase = Self.phase(of: event.phase)
            let room = phase == .began || (!tracker.isTracking && phase == .changed)
                ? Self.horizontalScrollRoom(in: window, at: event.locationInWindow)
                : .none
            let fingerDeltaX = MacSidebarSwipeTracker.physicalFingerDeltaX(
                scrollingDeltaX: event.scrollingDeltaX, isDirectionInverted: event.isDirectionInvertedFromDevice
            )
            if let action = tracker.handle(
                phase: phase, fingerDeltaX: fingerDeltaX, fingerDeltaY: event.scrollingDeltaY,
                isPanelOpen: isOpen(), scrollRoom: room
            ) {
                apply(action)
            }
            return event
        }

        private func apply(_ action: MacSidebarSwipeTracker.Action) {
            switch action {
            case .open: onOpen()
            case .close: onClose()
            }
        }

        private static func phase(of eventPhase: NSEvent.Phase) -> MacSidebarSwipeTracker.Phase {
            if eventPhase.contains(.began) {
                return .began
            }
            if eventPhase.contains(.changed) {
                return .changed
            }
            if eventPhase.contains(.ended) {
                return .ended
            }
            if eventPhase.contains(.cancelled) {
                return .cancelled
            }
            return .other
        }

        private static func horizontalScrollRoom(in window: NSWindow, at windowPoint: NSPoint) -> MacSidebarSwipeTracker.ScrollRoom {
            guard let contentView = window.contentView else {
                return .none
            }
            let contentPoint = contentView.convert(windowPoint, from: nil)
            var current: NSView? = contentView.hitTest(contentPoint)
            while let view = current {
                if let scrollView = view as? NSScrollView, let documentView = scrollView.documentView {
                    let visible = scrollView.contentView.bounds
                    let documentFrame = documentView.frame
                    if documentFrame.width > visible.width + 1 {
                        return MacSidebarSwipeTracker.ScrollRoom(
                            canScrollLeft: visible.minX > documentFrame.minX + 1,
                            canScrollRight: visible.maxX < documentFrame.maxX - 1
                        )
                    }
                }
                current = view.superview
            }
            return .none
        }
    }
#endif
