import XCTest
import notify

@MainActor
extension PRHubUITestCase {
    func traceIssue208(_ action: String, _ gesture: () throws -> Void) rethrows {
        XCTAssertEqual(notify_post("net.prhub.fixture.issue208.press"), UInt32(NOTIFY_STATUS_OK))
        let start = ProcessInfo.processInfo.systemUptime
        try gesture()
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        print("Issue 208", action, elapsed)
        // The probe samples independently. Avoid generating AX traffic during the recording.
        let remaining = 71 - elapsed
        if remaining > 0 {
            RunLoop.current.run(until: Date.now.addingTimeInterval(remaining))
        }
        let probe = app.descendants(matching: .any)["issue-208-animations"].firstMatch
        let trace = (probe.value as? String) ?? "No layer history available"
        XCTAssertTrue(trace.hasSuffix("Complete"))
        let report = "\(action) started \(start), elapsed \(elapsed)\n\(trace)"
        print("Issue 208 layers", report)
        let attachment = XCTAttachment(string: report)
        attachment.name = "Issue 208 \(action) layer activity"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
