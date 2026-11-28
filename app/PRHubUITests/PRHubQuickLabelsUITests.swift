import XCTest

/// Configuring Quick Labels in Settings (exact name, prefix rule, and quick-add from seen labels) turns matching
/// repository labels into one-tap checkboxes directly on an open PR, and removing a rule hides its checkbox.
@MainActor
final class PRHubQuickLabelsUITests: PRHubUITestCase {
    private let checkout = "Show a retry button when checkout fails"

    @MainActor override func setUp() async throws {
        try await super.setUp()
        XCUIDevice.shared.orientation = .portrait
    }

    func testSettingsQuickLabelsUpdatePRCheckboxesLive() {
        app.launch(["-PRHubPaired", "-prhubAlertsDeclined", "YES"], appearance: .light)
        app.openPR(checkout)
        XCTAssertTrue(app.buttons["pr-labels-edit"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["pr-quick-label-auto-merge"].exists, "no quick labels configured yet")

        // Configure exact, prefix, and seen-label rules in Settings.
        app.go(to: .settings)
        let input = app.textFields["quick-label-input"]
        XCTAssertTrue(app.scrollSettings(to: input), "Quick labels input in Settings")
        XCTAssertTrue(app.staticTexts["quick-labels-empty"].exists)

        type("auto-merge", into: input)
        app.buttons["quick-label-add"].tap()
        XCTAssertTrue(app.buttons["quick-label-remove-exact:auto-merge"].waitForExistence(timeout: 5))

        let prefixSegment = app.segmentedControls["quick-label-match-kind"].buttons["Prefix"]
        XCTAssertTrue(prefixSegment.waitForExistence(timeout: 5))
        prefixSegment.tap()
        type("bot:", into: input)
        app.buttons["quick-label-add"].tap()
        XCTAssertTrue(app.buttons["quick-label-remove-prefix:bot:"].waitForExistence(timeout: 5))

        let seenNeedsQA = app.buttons["quick-label-seen-needs-qa"]
        XCTAssertTrue(app.scrollSettings(to: seenNeedsQA))
        seenNeedsQA.tap()
        XCTAssertTrue(app.buttons["quick-label-remove-exact:needs-qa"].waitForExistence(timeout: 5))
        _ = app.scrollSettings(to: app.buttons["quick-label-remove-exact:auto-merge"], up: false)
        recordScreenshot("quick-labels-settings-light")

        // Return to the already-open PR: all three matching labels render directly as one-tap checkboxes.
        app.go(to: .prs)
        let autoMerge = app.buttons["pr-quick-label-auto-merge"]
        let botReview = app.buttons["pr-quick-label-bot:review"]
        let needsQA = app.buttons["pr-quick-label-needs-qa"]
        XCTAssertTrue(autoMerge.waitForExistence(timeout: 10), "exact quick label on PR")
        XCTAssertTrue(botReview.waitForExistence(timeout: 5), "prefix quick label on PR")
        XCTAssertTrue(needsQA.waitForExistence(timeout: 5), "seen quick label on PR")

        autoMerge.tap()
        XCTAssertTrue(waitFor { autoMerge.label == "auto-merge, on" }, "checked live: \(autoMerge.label)")
        recordScreenshot("quick-labels-pr-toggled")

        // Removing a rule in Settings removes its checkbox on the PR.
        app.go(to: .settings)
        let removeNeedsQA = app.buttons["quick-label-remove-exact:needs-qa"]
        XCTAssertTrue(app.scrollSettings(to: removeNeedsQA, up: false))
        removeNeedsQA.tap()
        XCTAssertTrue(waitFor { !removeNeedsQA.exists })

        app.go(to: .prs)
        XCTAssertTrue(waitFor { !needsQA.exists }, "removed quick label disappears from PR")
        XCTAssertTrue(autoMerge.exists && autoMerge.label == "auto-merge, on")
    }
}
