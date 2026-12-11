import XCTest

@MainActor
final class PRHubHandednessUITests: PRHubUITestCase {
    func testHandednessIsAvailableInSettingsAndAbsentFromPRToolbars() {
        app.launch(["-PRHubPaired", "-prhubAlertsDeclined", "YES"], appearance: .light)

        let checkout = "Show a retry button when checkout fails"
        XCTAssertTrue(app.buttons["pr-org-filter"].firstMatch.waitForExistence(timeout: 15), "PR queue toolbar")
        XCTAssertFalse(app.buttons["pr-handedness-toggle"].exists, "no handedness control in the queue toolbar")

        app.openPR(checkout)
        let reference = app.staticTexts["pr-reference"].firstMatch
        XCTAssertTrue(reference.waitForExistence(timeout: 10), "PR detail opened")
        XCTAssertFalse(app.buttons["pr-detail-handedness-toggle"].exists, "no handedness control in the PR toolbar")

        app.go(to: .settings)
        let leftSegment = app.buttons["Left-handed"].firstMatch
        let rightSegment = app.buttons["Right-handed"].firstMatch
        XCTAssertTrue(app.scrollSettings(to: leftSegment), "Handedness picker in Settings")
        XCTAssertTrue(rightSegment.exists)

        leftSegment.tap()
        let summary = app.staticTexts["settings-handedness-summary"].firstMatch
        XCTAssertTrue(waitFor { summary.exists && summary.label.contains("left") }, "Settings applies Left-handed")

        app.go(to: .prs)
        XCTAssertTrue(reference.waitForExistence(timeout: 10), "PR stays open after switching handedness")
        XCTAssertFalse(app.buttons["pr-detail-handedness-toggle"].exists, "no handedness control in Left-handed layout")

        app.go(to: .settings)
        XCTAssertTrue(app.scrollSettings(to: rightSegment), "Handedness picker in Settings")
        XCTAssertTrue(waitFor { summary.exists && summary.label.contains("left") }, "Settings keeps the selection")
        rightSegment.tap()
        XCTAssertTrue(waitFor { summary.exists && summary.label.contains("right") }, "Settings applies Right-handed")
    }
}
