import XCTest

/// Trace only (jai/prhub#200, #208): times each hardware key and the teardown's first idle wait, and prints what the
/// app was animating. The probe's value is read without waiting for the app to idle.
@MainActor
extension PRHubUITestCase {
    func traceIdle(_ action: String, _ gesture: () -> Void) {
        let start = ProcessInfo.processInfo.systemUptime
        gesture()
        print("Issue 200 idle", action, ProcessInfo.processInfo.systemUptime - start)
    }

    func dumpIdleTrace(_ label: String) {
        let probe = app.descendants(matching: .any)["issue-200-idle"].firstMatch
        let trace = (probe.value as? String) ?? "No idle trace available"
        print("Issue 200 idle trace \(label) at \(ProcessInfo.processInfo.systemUptime)\n\(trace)\nIssue 200 idle trace end")
    }

    /// The teardown's first step: XCTest waits for the app to idle before and after it.
    func traceTeardownIdle() {
        Thread.sleep(forTimeInterval: 4)
        dumpIdleTrace("before teardown")
        let start = ProcessInfo.processInfo.systemUptime
        XCUIDevice.shared.appearance = .light
        print("Issue 200 idle teardown appearance", ProcessInfo.processInfo.systemUptime - start)
        dumpIdleTrace("after teardown appearance")
    }
}
