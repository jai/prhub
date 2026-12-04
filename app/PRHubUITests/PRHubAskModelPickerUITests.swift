import XCTest

/// PR Ask AI's model and reasoning picker: surfaces only the harness-allowed models and levels, and updates the chip
/// cleanly when switching model or reasoning effort.
@MainActor
final class PRHubAskModelPickerUITests: PRHubUITestCase {
    func testAskSheetShowsHarnessModelPickerAndSwitchesModelAndEffort() {
        app.launch(["-PRHubPaired"], appearance: .light)

        let row = app.staticTexts["Show a retry button when checkout fails"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), "sample PR row is visible")
        row.tap()

        let askButton = app.buttons["pr-ask"].firstMatch
        XCTAssertTrue(askButton.waitForExistence(timeout: 10), "Ask AI button on PR screen")
        askButton.tap()

        XCTAssertTrue(app.navigationBars["web#412"].waitForExistence(timeout: 10), "Ask sheet opened")

        let chip = app.buttons["modelReasoningChip"].firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 10), "model and reasoning chip is visible")
        XCTAssertTrue(chip.label.contains("Opus 5.5 · medium"), "starts on Worker default: \(chip.label)")
        recordScreenshot("ask-model-picker-default")

        chip.tap()
        let sonnet = app.buttons["Sonnet 5.5"].firstMatch
        XCTAssertTrue(sonnet.waitForExistence(timeout: 5), "Sonnet 5.5 offered in Model menu")
        XCTAssertTrue(app.buttons["Haiku 5.5"].firstMatch.exists, "Haiku 5.5 offered in Model menu")
        XCTAssertTrue(app.buttons["Opus 5.5"].firstMatch.exists, "Opus 5.5 offered in Model menu")
        XCTAssertTrue(app.buttons["Low"].firstMatch.exists, "Low effort offered in Reasoning menu")
        XCTAssertTrue(app.buttons["Medium"].firstMatch.exists, "Medium effort offered in Reasoning menu")
        XCTAssertTrue(app.buttons["High"].firstMatch.exists, "High effort offered in Reasoning menu")
        recordScreenshot("ask-model-picker-menu")

        sonnet.tap()
        XCTAssertTrue(
            waitFor(timeout: 5) { chip.label.contains("Sonnet 5.5 · medium") },
            "chip updated to Sonnet 5.5 · medium, got: \(chip.label)"
        )

        chip.tap()
        let high = app.buttons["High"].firstMatch
        XCTAssertTrue(high.waitForExistence(timeout: 5), "High effort offered for Sonnet 5.5")
        high.tap()
        XCTAssertTrue(
            waitFor(timeout: 5) { chip.label.contains("Sonnet 5.5 · high") },
            "chip updated to Sonnet 5.5 · high, got: \(chip.label)"
        )
        recordScreenshot("ask-model-picker-selected")
    }

    func testAskSheetAutoApproveChipTogglesAndPersistsAcrossChats() {
        verifyAutoApproveFlow(in: .light, tag: "light")
        verifyAutoApproveFlow(in: .dark, tag: "dark")
    }

    private func verifyAutoApproveFlow(in appearance: XCUIDevice.Appearance, tag: String) {
        app.launch(["-PRHubPaired"], appearance: appearance)

        let row = app.staticTexts["Show a retry button when checkout fails"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), "sample PR row is visible")
        row.tap()

        let askButton = app.buttons["pr-ask"].firstMatch
        XCTAssertTrue(askButton.waitForExistence(timeout: 10), "Ask AI button on PR screen")
        askButton.tap()

        XCTAssertTrue(app.navigationBars["web#412"].waitForExistence(timeout: 10), "Ask sheet opened")

        let modelChip = app.buttons["modelReasoningChip"].firstMatch
        let autoApprove = app.buttons["pr-ask-auto-approve"].firstMatch
        XCTAssertTrue(modelChip.waitForExistence(timeout: 10), "model chip is visible")
        XCTAssertTrue(autoApprove.waitForExistence(timeout: 10), "Auto-approve chip is visible")
        let continueButton = app.buttons["Continue"].firstMatch
        if continueButton.exists {
            continueButton.tap()
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.3))
        }
        XCTAssertEqual(autoApprove.value as? String, "Off", "Auto-approve defaults to Off")
        XCTAssertGreaterThan(autoApprove.frame.minX, modelChip.frame.minX, "Auto-approve sits beside model chip")
        recordScreenshot("ask-auto-approve-off-\(tag)")

        autoApprove.tap()
        XCTAssertTrue(
            waitFor(timeout: 5) { (autoApprove.value as? String) == "On" },
            "Auto-approve toggled On, got: \(String(describing: autoApprove.value))"
        )
        RunLoop.current.run(until: Date.now.addingTimeInterval(0.35))
        recordScreenshot("ask-auto-approve-on-\(tag)")

        // Dismiss and reopen: persisted Auto-approve stays On.
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(askButton.waitForExistence(timeout: 10), "returned to PR screen")
        askButton.tap()
        XCTAssertTrue(app.navigationBars["web#412"].waitForExistence(timeout: 10), "Ask sheet reopened")
        XCTAssertTrue(autoApprove.waitForExistence(timeout: 10))
        XCTAssertEqual(autoApprove.value as? String, "On", "Auto-approve persisted across sheet reopen")
    }
}
