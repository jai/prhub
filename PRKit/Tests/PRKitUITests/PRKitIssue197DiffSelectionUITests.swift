import XCTest

/// The PRKit UI plan runs this fixture on both iPhone and iPad. Use the actual edit menu and pasteboard.
@MainActor
final class PRKitIssue197DiffSelectionUITests: PRHubUITestCase {
    func testIssue197CopyAcrossRowsInLightMode() {
        copyAcrossRows(.light)
    }

    func testIssue197CopyAcrossRowsInDarkMode() {
        copyAcrossRows(.dark)
    }

    func testIssue197ScrollingAndTappingACodeRow() {
        openDiff(.light)
        let first = app.cells["diff-line-4"]
        let later = app.cells["diff-line-28"]
        XCTAssertTrue(first.isHittable)
        app.tables.firstMatch.swipeUp(velocity: .slow)
        XCTAssertTrue(waitFor { !first.isHittable && later.isHittable }, "Scrolling reaches a different group of rows")
        XCTAssertFalse(app.buttons["inline-composer-send"].exists)
        app.waitForStill(later)
        later.tap()
        XCTAssertTrue(app.buttons["inline-composer-send"].waitForExistence(timeout: 5), "A tap opens the comment box")
    }

    func testIssue197ScrollSample() {
        openDiff(.light)
        let table = app.tables.firstMatch
        for _ in 0 ..< 6 {
            table.swipeUp(velocity: .fast)
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.8))
        }
        XCTAssertFalse(app.cells["diff-line-4"].isHittable)
        recordScreenshot("issue-197-scroll")
    }

    private func copyAcrossRows(_ appearance: XCUIDevice.Appearance) {
        openDiff(appearance)
        let group = app.cells["diff-line-5"]
        let closingBrace = app.cells["diff-line-7"]
        XCTAssertTrue(group.isHittable && closingBrace.isHittable)
        let clipboard = UIPasteboard.general
        clipboard.string = "Before Copy"
        defer { clipboard.string = nil }

        // The fixture uses the default 12-point monospaced font, a three-digit gutter and two spaces of indentation.
        let font = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let column = ("M" as NSString).size(withAttributes: [.font: font]).width
        let codeX = 4 + ceil(3 * column) + 4 + 6 + ceil(column) + 2
        let start = group.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: codeX + 4.5 * column, dy: 0))
        let end = closingBrace.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: codeX + 1.5 * column, dy: 0))
        start.press(forDuration: 0.8, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)

        let menuItem = app.menuItems["Copy"].firstMatch
        let button = app.buttons["Copy"].firstMatch
        let hasCopy = waitFor { menuItem.exists || button.exists }
        let theme = appearance == .light ? "light" : "dark"
        recordScreenshot("issue-197-\(theme)")
        XCTAssertTrue(hasCopy, "Dragging from group through the closing brace offers Copy")
        XCTAssertFalse(app.buttons["inline-composer-send"].exists)
        (menuItem.exists ? menuItem : button).tap()
        let expected = "group  = \"deploy\"\n  member = \"member_1\"\n}"
        XCTAssertTrue(waitFor { clipboard.string == expected }, "Copied \(clipboard.string ?? "nothing")")
    }

    private func openDiff(_ appearance: XCUIDevice.Appearance) {
        app.launch(["-PRHubPaired", "-PRHubLongDiff", "-prhubAlertsDeclined", "YES"], appearance: appearance)
        let row = app.staticTexts["Give the deploy team access to staging"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let diff = app.buttons["pr-files-changed"]
        XCTAssertTrue(diff.waitForExistence(timeout: 5))
        diff.tap()
        let code = app.cells["diff-line-4"]
        XCTAssertTrue(code.waitForExistence(timeout: 5))
        app.waitForStill(code)
    }
}
