import XCTest

@MainActor
final class PRHubMacIssue205LaunchUITests: PRHubMacUITestCase {
    private func launchWithUnavailableFixture() {
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-PRHubPaired", "-PRHubIssue205Stall"]
        app.launch()
        XCTFail("The fixture should still be waiting for startup")
    }

    func testIssue205AFirstLaunchStalls() {
        launchWithUnavailableFixture()
    }

    func testIssue205BSecondLaunchStalls() {
        launchWithUnavailableFixture()
    }

    func testIssue205CShouldNotRunAfterTwoLaunchTimeouts() {
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-PRHubPaired"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["pr-list-page"].firstMatch.waitForExistence(timeout: 15))
    }
}
