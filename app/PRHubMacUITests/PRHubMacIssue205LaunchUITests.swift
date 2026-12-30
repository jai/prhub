import XCTest

@MainActor
final class PRHubMacIssue205LaunchUITests: PRHubMacUITestCase {
    // The UI runner can restart between tests. Keep the start time outside its process.
    private var startTime: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("issue205-first-launch")
    }

    private func launchFixture() {
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-PRHubPaired"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["pr-list-page"].firstMatch.waitForExistence(timeout: 15))
    }

    func testIssue205AWaitForAnEventThatNeverArrives() throws {
        launchFixture()
        try Data().write(to: startTime, options: .atomic)
        let event = XCTestExpectation(description: "a fixture event that never arrives")
        _ = XCTWaiter().wait(for: [event], timeout: 180)
        XCTFail("The runner stayed in the first test for the full wait")
    }

    func testIssue205BNextFixtureLaunchesWithinTheBudget() throws {
        let values = try startTime.resourceValues(forKeys: [.contentModificationDateKey])
        let started = try XCTUnwrap(values.contentModificationDate)
        defer { try? FileManager.default.removeItem(at: startTime) }
        launchFixture()
        XCTAssertLessThan(Date().timeIntervalSince(started), 150, "The previous wait delayed this launch")
    }
}
