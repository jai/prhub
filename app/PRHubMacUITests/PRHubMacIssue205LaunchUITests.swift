import AppKit
import XCTest

@MainActor
final class PRHubMacIssue205LaunchUITests: PRHubMacUITestCase {
    private func launchFixture() {
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-PRHubPaired"]
        app.launch()
        XCTAssertTrue(app.buttons.matching(
            NSPredicate(format: "label CONTAINS %@", "Show a retry button when checkout fails")
        ).firstMatch.waitForExistence(timeout: 15))
    }

    func testIssue205AStoppedFixtureDoesNotBlockTheNextLaunch() throws {
        launchFixture()
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: "com.jaigovindani.prreview")
        let fixture = try XCTUnwrap(running.first)
        XCTAssertEqual(running.count, 1)
        XCTAssertEqual(kill(fixture.processIdentifier, SIGSTOP), 0)
        app.terminate()
        launchFixture()
    }

    func testIssue205NextTestCanLaunch() {
        launchFixture()
    }
}
