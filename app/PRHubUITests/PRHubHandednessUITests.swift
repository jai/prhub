import XCTest

/// Settings handedness picker and toolbar quick switch stay synchronized across tabs and persist cleanly.
@MainActor
final class PRHubHandednessUITests: PRHubUITestCase {
    func testSettingsHandednessPickerSyncsWithPRsToolbarToggle() {
        app.launch(["-PRHubPaired", "-PRHubSettings"], appearance: .light)

        let leftSegment = app.buttons["Left-handed"].firstMatch
        let rightSegment = app.buttons["Right-handed"].firstMatch
        XCTAssertTrue(app.scrollSettings(to: leftSegment), "Handedness picker in Settings")
        XCTAssertTrue(rightSegment.exists)

        leftSegment.tap()
        let summary = app.staticTexts["settings-handedness-summary"].firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 5))
        XCTAssertTrue(summary.label.contains("left"), "summary reflects Left-handed layout: \(summary.label)")

        app.go(to: .prs)
        let toggle = app.buttons["pr-handedness-toggle"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), "toolbar handedness toggle")
        XCTAssertEqual(toggle.label, "Switch to Right-handed")

        toggle.tap()
        XCTAssertTrue(waitFor { toggle.label == "Switch to Left-handed" }, "toolbar switches back to Right-handed")

        app.go(to: .settings)
        XCTAssertTrue(summary.waitForExistence(timeout: 5))
        XCTAssertTrue(summary.label.contains("right"), "Settings reflects toolbar switch: \(summary.label)")
    }
}
