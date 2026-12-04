import XCTest

/// Settings on macOS: opening Settings (`⌘,`) on a hosted account displays detected/connected org installations,
/// the Refresh action, and the accurate "Manage or install on more orgs" CTA.
@MainActor
final class PRHubMacSettingsUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        app.terminate()
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    func testSettingsShowsConnectedOrgsAndRefreshAction() {
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-PRHubHosted"]
        app.launch()
        XCTAssertTrue(element("pr-list-page").waitForExistence(timeout: 30), "the PRs window")

        app.activate()
        app.typeKey(",", modifierFlags: .command)

        let settings = element("prhub-settings")
        XCTAssertTrue(settings.waitForExistence(timeout: 10), "the Settings window")
        XCTAssertTrue(element("github-installation-octocat").waitForExistence(timeout: 10))
        let acme = element("github-installation-acme")
        XCTAssertTrue(acme.exists)
        XCTAssertTrue(acme.label.contains("Connected"))
        XCTAssertTrue(element("github-access-refresh").exists)
        let manage = element("github-access-add-account")
        XCTAssertTrue(manage.exists)
        XCTAssertEqual(manage.label, "Manage or install on more orgs")
    }
}
