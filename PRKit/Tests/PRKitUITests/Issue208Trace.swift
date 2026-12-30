import XCTest

@MainActor
extension PRHubUITestCase {
    func traceIssue208(_ action: String, _ gesture: () -> Void) {
        let start = ProcessInfo.processInfo.systemUptime
        gesture()
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        print("Issue 208", action, elapsed)
        guard elapsed > 10 || ProcessInfo.processInfo.environment["ISSUE208_SMOKE"] == "1" else { return }
        let probe = app.descendants(matching: .any)["issue-208-animations"].firstMatch
        let trace = (probe.value as? String) ?? "No layer history available"
        let report = "\(action) started \(start), elapsed \(elapsed)\n\(trace)"
        print("Issue 208 layers", report)
        let attachment = XCTAttachment(string: report)
        attachment.name = "Issue 208 \(action) layer activity"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
