import XCTest

/// The Search tab on iPhone and iPad: queries the synced PR index (sample PRs in fixture mode), filters by state,
/// and opens a tapped result directly into its PR detail screen.
@MainActor
final class PRHubSearchUITests: PRHubUITestCase {
    func testSearchTabFiltersAndOpensAPullRequest() {
        app.launchArguments = ["-PRHubPaired"]
        app.launch()

        app.go(to: .search)
        let field = app.textFields["prhub-search-field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), "the search field")
        XCTAssertTrue(app.staticTexts["prhub-search-status"].waitForExistence(timeout: 5), "indexed count")

        let mergedFilter = app.buttons["prhub-search-filter-merged"].firstMatch
        XCTAssertTrue(mergedFilter.waitForExistence(timeout: 5), "merged filter chip")
        mergedFilter.tap()

        let allFilter = app.buttons["prhub-search-filter-all"].firstMatch
        allFilter.tap()

        type("#412", into: field)
        let row = app.buttons["prhub-search-row-acme/web#412"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "matching PR row #412")
        recordScreenshot("search-tab-filtered")

        row.tap()
        XCTAssertTrue(
            app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] %@", "#412")).firstMatch
                .waitForExistence(timeout: 10),
            "tapping a search result opens the PR detail view"
        )
    }
}
