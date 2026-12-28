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
            RunLoop.current.run(until: Date.now.addingTimeInterval(1))
            let keyboard = app.keyboards.firstMatch
            let bottom = keyboard.exists ? keyboard.frame.minY : app.windows.firstMatch.frame.maxY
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

    /// A retained draft reopens without taking focus, just like typing with the software keyboard hidden.
    func testIssue200ReopenBelowTheFoldWithoutKeyboard() throws {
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
        // Drag the page margin, which stays outside the editor's own scroll region.
        let window = app.windows.firstMatch
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.2))
        let end = window.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.52))
        for _ in 0 ..< 4 {
            guard !request.isHittable else { break }
            start.press(forDuration: 0.05, thenDragTo: end)
            app.waitForStill(request)
        }
        XCTAssertTrue(request.isHittable)
        request.tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))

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
}
