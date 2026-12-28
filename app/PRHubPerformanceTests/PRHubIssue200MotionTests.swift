import XCTest

/// Run only from the daily motion target. The fixture keeps every gesture local.
@MainActor
final class PRHubIssue200MotionTests: PRHubUITestCase {
    func testIssue200ReviewMotion() {
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCUIDevice.shared.orientation = .landscapeLeft
        }
        app.launch(["-PRHubPaired", "-prhubAlertsDeclined", "YES", "-PRHubMotionProbe"], appearance: .light)
        app.openPR("Show a retry button when checkout fails")
        for action in ["request-changes", "request-changes", "approve", "comment"] {
            checkOpening(action)
        }
        app.buttons["pr-files-changed"].tap()
        let table = app.tables.firstMatch
        XCTAssertTrue(table.waitForExistence(timeout: 10))
        table.swipeUp(velocity: .slow)
        app.back()
        app.go(to: .settings)
        app.go(to: .prs)
    }

    private func checkOpening(_ action: String) {
        let button = app.buttons["pr-review-\(action)"]
        let field = app.descendants(matching: .any)["inline-composer-field"].firstMatch
        let send = app.buttons["inline-composer-send"]
        let cancel = app.buttons["Cancel"]
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        XCTAssertTrue(app.reveal(button))
        let before = button.frame
        button.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        RunLoop.current.run(until: Date.now.addingTimeInterval(1))
        let keyboard = app.keyboards.firstMatch
        let bottom = keyboard.exists ? keyboard.frame.minY : app.windows.firstMatch.frame.maxY
        let fits = before.maxY + send.frame.maxY - button.frame.maxY < bottom - 8
        let movement = abs(button.frame.minY - before.minY)
        print("ReviewMotion \(action) \(fits ? 1 : 0) \(movement) \(send.frame.maxY - bottom)")
        recordScreenshot("motion-\(action)")
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        cancel.tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        app.waitForStill(button)
    }
}
