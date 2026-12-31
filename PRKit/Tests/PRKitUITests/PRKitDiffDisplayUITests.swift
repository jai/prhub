import XCTest

/// Diff display options popover (`Aa` in the diff toolbar) and iPhone landscape orientation: toggling Wrap vs Scroll,
/// switching Line numbers (Compact / Both / Off), changing Font size presets, and rotating an iPhone into landscape
/// so the sticky file header and code expand cleanly.
@MainActor
final class PRKitDiffDisplayUITests: PRHubUITestCase {
    private static let checkout = "Show a retry button when checkout fails"

    override func setUpUI() {
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDownUI() {
        XCUIDevice.shared.orientation = .portrait
    }

    func testDiffDisplayPopoverChangesWrappingLineNumbersAndFontSize() {
        openDiff()
        let firstLine = app.cells.matching(NSPredicate(format: "identifier BEGINSWITH 'diff-line-'")).firstMatch
        XCTAssertTrue(firstLine.waitForExistence(timeout: 5))
        let initialHeight = firstLine.frame.height

        let menu = app.buttons["diff-display-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5), "Aa display options button in diff toolbar")
        menu.tap()

        let popover = app.descendants(matching: .any)["diff-display-popover"].firstMatch
        XCTAssertTrue(popover.waitForExistence(timeout: 5), "diff display popover opens")
        recordScreenshot("diff-display-popover-open")

        // Toggle wrapping to Horizontal Scroll and back to Wrap.
        let wrapping = popover.segmentedControls["diff-display-wrapping"].firstMatch
        let scrollSegment = wrapping.buttons["Scroll"].firstMatch
        XCTAssertTrue(scrollSegment.waitForExistence(timeout: 3))
        scrollSegment.tap()
        XCTAssertTrue(scrollSegment.isSelected)

        let wrapSegment = wrapping.buttons["Wrap"].firstMatch
        wrapSegment.tap()
        XCTAssertTrue(wrapSegment.isSelected)

        // Switch line numbers across Off, Both, and Compact.
        let numbers = popover.segmentedControls["diff-display-line-numbers"].firstMatch
        XCTAssertTrue(numbers.waitForExistence(timeout: 3))
        numbers.buttons["Off"].tap()
        XCTAssertTrue(numbers.buttons["Off"].isSelected)
        numbers.buttons["Both"].tap()
        XCTAssertTrue(numbers.buttons["Both"].isSelected)
        numbers.buttons["Compact"].tap()
        XCTAssertTrue(numbers.buttons["Compact"].isSelected)

        // Increase font size via the Large preset and confirm the open diff redraws taller.
        let largePreset = popover.buttons["diff-display-size-large"].firstMatch
        XCTAssertTrue(largePreset.waitForExistence(timeout: 3))
        largePreset.tap()
        let sizeValue = popover.staticTexts["diff-display-size-value"].firstMatch
        XCTAssertTrue(waitFor { sizeValue.label == "15 pt" }, "size updates to 15 pt: \(sizeValue.label)")

        // Dismiss popover and verify the open diff redrew with the larger font.
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.8)).tap()
        XCTAssertTrue(waitFor { firstLine.exists && firstLine.frame.height > initialHeight }, "diff redrew larger")
    }

    func testDiffWorksInLandscapeAndExpandsHeader() {
        openDiff()
        let header = app.buttons["file-header-0"]
        XCTAssertTrue(header.waitForExistence(timeout: 5))
        let portraitWindow = app.windows.firstMatch.frame
        let portraitHeaderWidth = header.frame.width
        recordScreenshot("diff-portrait-before-rotate")

        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(
            waitFor(timeout: 5) {
                let frame = self.app.windows.firstMatch.frame
                return frame.width > frame.height
            },
            "window rotates to landscape"
        )
        XCTAssertTrue(
            waitFor(timeout: 5) { header.exists && header.frame.width > portraitHeaderWidth + 100 },
            "sticky file header expands to landscape width"
        )
        let landscapeWindow = app.windows.firstMatch.frame
        XCTAssertGreaterThan(landscapeWindow.width, portraitWindow.width)
        XCTAssertGreaterThanOrEqual(header.frame.minX, landscapeWindow.minX, "header is not clipped on the left")
        XCTAssertLessThanOrEqual(header.frame.maxX, landscapeWindow.maxX, "header fits inside landscape width")
        XCTAssertTrue(app.buttons["diff-display-menu"].waitForExistence(timeout: 3))
        recordScreenshot("diff-landscape-after-rotate")

        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(
            waitFor(timeout: 5) {
                let frame = self.app.windows.firstMatch.frame
                return frame.height > frame.width
            },
            "window rotates back to portrait"
        )
    }

    private func openDiff() {
        app.launch(["-PRHubPaired", "-prhubAlertsDeclined", "YES"], appearance: .light)
        app.openPR(Self.checkout)
        let files = app.buttons["pr-files-changed"].firstMatch
        XCTAssertTrue(app.reveal(files), "Files changed on the PR's page")
        files.tap()
        XCTAssertTrue(app.buttons["file-header-0"].waitForExistence(timeout: 10))
    }
}
