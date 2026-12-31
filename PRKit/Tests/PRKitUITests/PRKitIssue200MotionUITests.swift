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
        let request = app.buttons["pr-review-request-changes"].firstMatch
        let field = app.textFields["inline-composer-field"].firstMatch
        let send = app.buttons["inline-composer-send"].firstMatch
        let cancel = app.buttons["Cancel"]
        XCTAssertTrue(request.waitForExistence(timeout: 10))
        var motionFailures: [String] = []
        var checkedOpenings = 0
        for action in ["request-changes", "request-changes", "approve", "comment"] {
            let button = app.buttons["pr-review-\(action)"].firstMatch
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
            let sendFrame = send.frame
            let after = button.frame
            XCTAssertLessThanOrEqual(sendFrame.maxY, bottom + 1)
            // When the box fits in the space below the row, opening it should leave the row in place.
            if before.maxY + sendFrame.maxY - after.maxY < bottom - 8 {
                checkedOpenings += 1
                let movement = abs(after.minY - before.minY)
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

    /// A retained draft reopens without taking focus, just like typing with the software keyboard hidden.
    func testIssue200ReopenBelowTheFoldWithoutKeyboard() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "The landscape iPad review page")
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch([
            "-PRHubPaired", "-prhubAlertsDeclined", "YES",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL",
        ], appearance: .light)
        app.openPR("Show a retry button when checkout fails")
        let request = app.buttons["pr-review-request-changes"].firstMatch
        let field = app.textFields["inline-composer-field"].firstMatch
        let send = app.buttons["inline-composer-send"].firstMatch
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(request.waitForExistence(timeout: 10))
        XCTAssertTrue(app.reveal(request))
        request.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let draft = (1 ... 15).map { "Review line \($0)" }.joined(separator: "\n")
        type(draft, into: field)
        closeKeepingDraft(request, field: field, keyboard: keyboard)

        // Back at the top of the page, there is room for the action row but not the editor below it.
        app.swipeDown(velocity: .fast)
        XCTAssertTrue(app.reveal(request))
        let before = request.frame.minY
        let bottom = app.windows.firstMatch.frame.maxY
        request.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        app.waitForStill(send)
        recordScreenshot("issue-200-retained-review")
        XCTAssertFalse(keyboard.exists, "the retained draft is not auto-focused")
        XCTAssertEqual(field.value as? String, draft)
        XCTAssertGreaterThan(before + send.frame.maxY - request.frame.minY, bottom, "the box started below the fold")
        XCTAssertTrue(app.isClearOfBars(send), "the whole editor, including Send, is visible")
    }

    func testIssue200LargeTextSendStaysAboveKeyboard() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "The narrow iPhone review page")
        XCUIDevice.shared.orientation = .portrait
        app.launch([
            "-PRHubPaired", "-prhubAlertsDeclined", "YES",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXL",
        ], appearance: .light)
        app.openPR("Show a retry button when checkout fails")
        let request = app.buttons["pr-review-request-changes"].firstMatch
        let field = app.textFields["inline-composer-field"].firstMatch
        let send = app.buttons["inline-composer-send"].firstMatch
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

        closeKeepingDraft(request, field: field, keyboard: keyboard)
        XCTAssertTrue(app.reveal(request))
        request.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        app.waitForStill(send)
        XCTAssertEqual(field.value as? String, draft)
        XCTAssertFalse(keyboard.exists, "the retained draft opens without focus")
        field.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        app.waitForStill(keyboard)
        waitForSend(send, above: keyboard)
        recordScreenshot("large-review-reopened")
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

    private func closeKeepingDraft(_ request: XCUIElement, field: XCUIElement, keyboard: XCUIElement) {
        // Drag the page margin, which stays outside the editor's own scroll region.
        let window = app.windows.firstMatch
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.2))
        let end = window.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.39))
        for _ in 0 ..< 4 {
            // XCTest can report a covered button as hittable while it is behind the navigation bar.
            guard !app.holdsOnceStill(request, {
                app.isClearOfBars(request) && (!keyboard.exists || request.frame.maxY <= keyboard.frame.minY)
            }) else { break }
            start.press(forDuration: 0.05, thenDragTo: end)
            app.waitForStill(request)
        }
        XCTAssertTrue(app.isClearOfBars(request))
        XCTAssertTrue(!keyboard.exists || request.frame.maxY <= keyboard.frame.minY)
        request.tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
    }
}
