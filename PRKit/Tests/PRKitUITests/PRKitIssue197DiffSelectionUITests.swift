import XCTest

/// The PRKit UI plan runs this fixture on both iPhone and iPad. Use the actual edit menu and pasteboard.
@MainActor
final class PRKitIssue197DiffSelectionUITests: PRHubUITestCase {
    private var column: CGFloat {
        let font = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        return ("M" as NSString).size(withAttributes: [.font: font]).width
    }

    func testIssue197ReferencePointer() {
        openDiff(.light)
        let group = app.cells["diff-line-5"]
        let reference = group.textViews["native-code"]
        XCTAssertTrue(reference.waitForExistence(timeout: 5))
        let codeX = reference.frame.minX - group.frame.minX
        let start = group.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: codeX + 4 * column, dy: 0))
        let end = app.cells["diff-line-7"].coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: codeX + 1.5 * column, dy: 0))
        start.click(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        recordScreenshot("issue-197-native-pointer")
        start.doubleClick()
        recordScreenshot("issue-197-native-word")
    }

    func testIssue197DiffDoubleClick() {
        openDiff(.dark)
        let group = app.cells["diff-line-5"]
        let code = group.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "group")).firstMatch
        let start = code.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: 4 * column, dy: 0))
        start.doubleClick()
        recordScreenshot("issue-197-diff-word")
    }

    private func openDiff(_ appearance: XCUIDevice.Appearance) {
        var arguments = ["-PRHubPaired", "-PRHubLongDiff", "-prhubAlertsDeclined", "YES"]
        if appearance == .light { arguments.append("-Reference197") }
        app.launch(arguments, appearance: appearance)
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
