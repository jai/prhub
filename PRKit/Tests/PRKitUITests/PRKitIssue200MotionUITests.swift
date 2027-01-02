import XCTest

/// Exercise the same opening gesture on both idioms. The fixture supplies the PR and all review data.
@MainActor
final class PRKitIssue200MotionUITests: PRHubUITestCase {
    func testIssue200ReviewMotion() {
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCUIDevice.shared.orientation = .landscapeLeft
        }
        app.launch(["-PRHubPaired", "-prhubAlertsDeclined", "YES"], appearance: .light)
        app.openPR("Show a retry button when checkout fails")
        let request = app.buttons["pr-review-request-changes"]
        let field = app.descendants(matching: .any)["inline-composer-field"].firstMatch
        let send = app.buttons["inline-composer-send"]
        let cancel = app.buttons["Cancel"]
        XCTAssertTrue(request.waitForExistence(timeout: 10))
        app.waitForStill(request)
        var motionFailures: [String] = []
        var checkedOpenings = 0
        for action in ["request-changes", "request-changes", "approve", "comment"] {
            let button = app.buttons["pr-review-\(action)"]
            XCTAssertTrue(app.reveal(button))
            let before = button.frame
            button.tap()
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            XCTAssertTrue(send.waitForExistence(timeout: 5))
            let keyboard = app.keyboards.firstMatch
            XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
            app.waitForStill(keyboard)
            app.waitForStill(send)
            let bottom = keyboard.frame.minY
            recordScreenshot("motion-\(action)")
            XCTAssertLessThanOrEqual(send.frame.maxY, bottom + 1)
            // When the box fits in the space below the row, opening it should leave the row in place.
            if before.maxY + send.frame.maxY - button.frame.maxY < bottom - 8 {
                checkedOpenings += 1
                let movement = abs(button.frame.minY - before.minY)
                if movement > 2 {
                    motionFailures.append("\(action) moved \(movement) pt")
                }
            }
            XCTAssertTrue(cancel.waitForExistence(timeout: 5))
            cancel.tap()
            XCTAssertTrue(field.waitForNonExistence(timeout: 5))
            app.waitForStill(button)
        }
        XCTAssertGreaterThan(checkedOpenings, 0, "At least one opening must fit")
        XCTAssertTrue(motionFailures.isEmpty, motionFailures.joined(separator: ", "))
    }

    /// A long draft stays in the box, whole, with the keyboard put away, and comes back to the keyboard with Send on it.
    /// It replaces testIssue200ReopenBelowTheFoldWithoutKeyboard (jai/prhub#230): the box now sits in the bottom bar,
    /// so it can no longer open below the fold, and a second tap on the bar no longer closes it to keep the draft.
    /// Putting the keyboard away is how a draft waits now.
    func testIssue200ADraftWaitsWholeInTheBoxWithTheKeyboardAway() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "The landscape iPad review page")
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch([
            "-PRHubPaired", "-prhubAlertsDeclined", "YES",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL",
        ], appearance: .light)
        app.openPR("Show a retry button when checkout fails")
        let request = app.buttons["pr-review-request-changes"]
        let field = app.descendants(matching: .any)["inline-composer-field"].firstMatch
        let send = app.buttons["inline-composer-send"]
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(request.waitForExistence(timeout: 10))
        XCTAssertTrue(app.reveal(request))
        request.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let draft = (1 ... 15).map { "Review line \($0)" }.joined(separator: "\n")
        type(draft, into: field)
        putKeyboardAway(keyboard)

        app.waitForStill(send)
        recordScreenshot("issue-200-waiting-review")
        XCTAssertEqual(field.value as? String, draft)
        XCTAssertTrue(app.isClearOfBars(send), "the whole editor, including Send, is visible")
        field.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        app.waitForStill(keyboard)
        waitForSend(send, above: keyboard)
        XCTAssertEqual(field.value as? String, draft)
        XCTAssertLessThanOrEqual(send.frame.maxY, keyboard.frame.minY, "Send on the keyboard again")
    }

    func testIssue200LargeTextSendStaysAboveKeyboard() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "The narrow iPhone review page")
        XCUIDevice.shared.orientation = .portrait
        app.launch([
            "-PRHubPaired", "-prhubAlertsDeclined", "YES",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXL",
        ], appearance: .light)
        app.openPR("Show a retry button when checkout fails")
        let request = app.buttons["pr-review-request-changes"]
        let field = app.descendants(matching: .any)["inline-composer-field"].firstMatch
        let send = app.buttons["inline-composer-send"]
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(request.waitForExistence(timeout: 10))
        XCTAssertTrue(app.reveal(request))
        request.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        app.waitForStill(keyboard)
        app.waitForStill(send)
        let initialHeight = field.frame.height
        var draft = ""
        var cappedHeight: CGFloat = 0
        for count in [6, 10, 15] {
            let lines = (1 ... count).map { "Line \($0)" }.joined(separator: "\n")
            type(String(lines.dropFirst(draft.count)), into: field)
            draft = lines
            waitForSend(send, above: keyboard)
            recordScreenshot("large-review-\(count)")
            XCTAssertEqual(field.value as? String, draft)
            XCTAssertTrue(keyboard.exists)
            XCTAssertLessThanOrEqual(send.frame.maxY, keyboard.frame.minY, "Send after \(count) lines")
            XCTAssertTrue(send.isHittable, "Send after \(count) lines")
            if count == 10 {
                cappedHeight = field.frame.height
                XCTAssertGreaterThan(cappedHeight, initialHeight)
            }
        }
        XCTAssertEqual(field.frame.height, cappedHeight, accuracy: 1)

        putKeyboardAway(keyboard)
        app.waitForStill(send)
        XCTAssertEqual(field.value as? String, draft)
        XCTAssertTrue(send.exists, "the box stays with the keyboard away")
        field.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        app.waitForStill(keyboard)
        waitForSend(send, above: keyboard)
        recordScreenshot("large-review-refocused")
        XCTAssertEqual(field.value as? String, draft)
        XCTAssertLessThanOrEqual(send.frame.maxY, keyboard.frame.minY, "Send after refocusing the retained draft")
        XCTAssertTrue(send.isHittable, "Send after refocusing the retained draft")
    }

    private func waitForSend(_ send: XCUIElement, above keyboard: XCUIElement) {
        // The field can finish typing before the page finishes revealing the buttons.
        _ = waitFor {
            app.holdsOnceStill(send) { send.frame.maxY <= keyboard.frame.minY && send.isHittable }
        }
    }

    /// A drag down the page from just under the nav bar, which puts the keyboard away (`.dismissesKeyboard`). The page
    /// always keeps a strip there above the box, however long the draft.
    private func putKeyboardAway(_ keyboard: XCUIElement) {
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        let window = app.windows.firstMatch
        let bar = app.navigationBars.firstMatch
        let top = (bar.exists ? bar.frame.maxY : window.frame.minY) + 12
        let origin = window.coordinate(withNormalizedOffset: .zero)
        let start = origin.withOffset(CGVector(dx: window.frame.width * 0.97, dy: top))
        let end = origin.withOffset(CGVector(dx: window.frame.width * 0.97, dy: keyboard.frame.minY + 40))
        for _ in 0 ..< 3 {
            guard keyboard.exists else { break }
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
            _ = keyboard.waitForNonExistence(timeout: 2)
        }
        XCTAssertFalse(keyboard.exists, "the keyboard is put away")
    }
}
