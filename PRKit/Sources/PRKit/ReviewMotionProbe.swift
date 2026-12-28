#if DEBUG && os(iOS)
import os
import UIKit

/// Debug fixture only. The animation interval excludes XCTest's own wait time.
@MainActor
final class ReviewMotionProbe: NSObject {
    static let shared = ReviewMotionProbe()
    private let log = OSLog(subsystem: "PRHub.Motion", category: .pointsOfInterest)
    private let logger = Logger(subsystem: "PRHub.Motion", category: "Frames")
    private var link: CADisplayLink?
    private var start = 0.0
    private var last = 0.0
    private var frames = 0
    private var late = 0.0
    private var longest = 0.0
    private var action = ""
    private var interval = OSSignpostID.invalid

    func begin(_ name: String) {
        guard ProcessInfo.processInfo.arguments.contains("-PRHubMotionProbe") else { return }
        finish()
        action = name
        frames = 0
        late = 0
        longest = 0
        start = CACurrentMediaTime()
        last = start
        interval = OSSignpostID(log: log)
        os_signpost(.begin, log: log, name: "Review", signpostID: interval, "%{public}@ isAnimation=YES", name)
        let display = CADisplayLink(target: self, selector: #selector(frame(_:)))
        display.add(to: .main, forMode: .common)
        link = display
    }

    @objc private func frame(_ display: CADisplayLink) {
        let now = CACurrentMediaTime()
        let gap = now - last
        let expected = display.targetTimestamp - display.timestamp
        if expected > 0, gap > expected * 1.5 {
            late += gap - expected
            longest = max(longest, gap)
        }
        last = now
        frames += 1
        if now - start >= 0.8 {
            finish()
        }
    }

    private func finish() {
        guard let link else { return }
        link.invalidate()
        self.link = nil
        let duration = last - start
        guard duration > 0 else { return }
        let ratio = Int(late * 1000 / duration)
        logger.notice("MotionResult \(self.action, privacy: .public) \(self.frames) \(ratio) \(Int(self.longest * 1000))")
        os_signpost(.end, log: log, name: "Review", signpostID: interval, "ms/s %d", ratio)
    }
}
#endif
