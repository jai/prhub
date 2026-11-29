import XCTest

/// Search on macOS: the PRs window's toolbar has a Search button opening the Search PRs window, which filters
/// indexed PRs and opens a clicked result in the PRs window.
@MainActor
final class PRHubMacSearchUITests: XCTestCase {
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

    func testThePRsWindowOpensSearchFromItsToolbar() {
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-PRHubPaired"]
        app.launch()
        XCTAssertTrue(element("pr-list-page").waitForExistence(timeout: 30), "the PRs window")

        let searchButton = element("prhub-mac-search")
        XCTAssertTrue(searchButton.waitForExistence(timeout: 5), "Search is in the PRs window's toolbar")

        let window = app.windows["prhub-search"]
        for _ in 0 ..< 3 where !window.exists {
            app.activate()
            searchButton.click()
            _ = window.waitForExistence(timeout: 5)
        }
        XCTAssertTrue(window.exists, "the Search PRs window")

        let field = window.textFields["prhub-search-field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the search field")
        XCTAssertTrue(window.buttons["prhub-search-row-acme/web#412"].waitForExistence(timeout: 10), "sample PR row")
    }
}
