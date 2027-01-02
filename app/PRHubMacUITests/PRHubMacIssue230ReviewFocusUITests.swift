import XCTest

/// The review box on a PR's page on the Mac (jai/prhub#230). The Mac has no software keyboard; its keyboard is the
/// editor's focus. One click opens the box and focuses its editor once. Cancel and Send each take the focus away once,
/// at once, and it does not come back. The review's toast covers none of the PR's title. The app counts each change
/// (`PRInputProbe`, `pr-fixture-input`).
@MainActor
final class PRHubMacIssue230ReviewFocusUITests: PRHubMacUITestCase {
    /// The longest the editor may keep focus with no box open.
    private let strayLimit = 100

    func testIssue230OpenAndCancelFocusTheEditorOnce() {
        let approve = openCheckout()
        assertFocus(gains: 0, losses: 0, "nothing before the click")
        approve.click()
        waitForBox()
        assertFocus(gains: 1, losses: 0, "the open")
        app.buttons["Cancel"].firstMatch.click()
        waitForClose()
        assertFocus(gains: 1, losses: 1, "the close")
    }

    func testIssue230SendTakesTheFocusOnceAndTheToastCoversNoneOfTheTitle() {
        let approve = openCheckout()
        approve.click()
        waitForBox()
        app.buttons["inline-composer-send"].firstMatch.click()
        let toast = element("pr-review-toast")
        XCTAssertTrue(toast.waitForExistence(timeout: 5))
        waitForClose()
        assertFocus(gains: 1, losses: 1, "the send")
        let title = element("pr-title")
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertFalse(toast.frame.intersects(title.frame), "toast \(toast.frame), title \(title.frame)")
    }

    // MARK: - Helpers

    /// The slow fixture review keeps the toast up for ten seconds.
    private func openCheckout() -> XCUIElement {
        app.launchArguments = [
            "-ApplePersistenceIgnoreState", "YES", "-PRHubAppearance", "light",
            "-PRHubPaired", "-PRHubSlowReview", "-PRHubCountInput",
        ]
        app.launch()
        let card = app.buttons.matching(
            NSPredicate(format: "identifier == 'list-pr-row' AND label BEGINSWITH 'Open, acme/web#412, '")
        ).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 30))
        app.activate()
        card.click()
        let approve = app.buttons["pr-review-approve"].firstMatch
        XCTAssertTrue(approve.waitForExistence(timeout: 15))
        return approve
    }

    private func waitForBox() {
        XCTAssertTrue(app.buttons["inline-composer-send"].firstMatch.waitForExistence(timeout: 5))
        settle()
    }

    private func waitForClose() {
        XCTAssertTrue(app.buttons["inline-composer-send"].firstMatch.waitForNonExistence(timeout: 5))
        settle()
    }

    private func settle() {
        RunLoop.current.run(until: Date.now.addingTimeInterval(2))
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    /// The app's count of the editor's focus gains and losses so far, and that the editor never kept focus with no box
    /// open for longer than `strayLimit`.
    private func assertFocus(gains: Int, losses: Int, _ step: String, line: UInt = #line) {
        let probe = element("pr-fixture-input")
        XCTAssertTrue(probe.waitForExistence(timeout: 5), "the fixture's input probe", line: line)
        let summary = [probe.value as? String, probe.label, probe.title].compactMap { $0 }.first { $0.contains("=") }
            ?? ""
        var values: [String: Int] = [:]
        for pair in summary.split(separator: " ") {
            let parts = pair.split(separator: "=")
            if parts.count == 2, let value = Int(parts[1]) {
                values[String(parts[0])] = value
            }
        }
        let seen = "\(step): \(summary)"
        XCTAssertEqual(values["gains"], gains, "focus gains, \(seen)", line: line)
        XCTAssertEqual(values["losses"], losses, "focus losses, \(seen)", line: line)
        XCTAssertEqual(values["strayShows"], 0, "focus taken with no box open, \(seen)", line: line)
        XCTAssertEqual(values["strayNow"], 0, "focus kept now with no box open, \(seen)", line: line)
        XCTAssertLessThan(values["strayMs"] ?? .max, strayLimit, "focus kept after the box closed, \(seen)", line: line)
    }
}
