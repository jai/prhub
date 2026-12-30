import XCTest

/// The PRKit UI plan runs this fixture on both iPhone and iPad. Use the actual edit menu and pasteboard.
@MainActor
final class PRKitIssue197DiffSelectionUITests: PRHubUITestCase {
    func testIssue197CopyAcrossRowsInLightMode() {
        copyAcrossRows(.light)
    }

    func testIssue197CopyAcrossRowsInDarkMode() {
        copyAcrossRows(.dark)
    }

    func testIssue197KeyboardCopyAfterReusingCells() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad hardware keyboard")
        openDiff(.light)
        let window = app.windows.firstMatch
        // The simulator sometimes drops the first hardware key after launching.
        window.typeKey(.shift, modifierFlags: [])
        let first = app.cells["diff-line-4"]
        first.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5)).press(forDuration: 0.8)
        XCTAssertTrue(waitFor { app.menuItems["Copy"].exists || app.buttons["Copy"].exists })
        window.typeKey("a", modifierFlags: [.command])
        let table = app.tables.containing(.cell, identifier: first.identifier).firstMatch
        table.swipeUp(velocity: .fast)
        XCTAssertTrue(waitFor { !first.isHittable }, "The first selected row has left the viewport")
        app.waitForStill(table)
        let clipboard = UIPasteboard.general
        clipboard.string = "Before Copy"
        defer { clipboard.string = nil }
        window.typeKey("c", modifierFlags: [.command])

        let expected = (1 ... 30).map { member in
            """
            resource "access_membership" "member_\(member)" {
              group  = "deploy"
              member = "member_\(member)"
            }

            """
        }.joined(separator: "\n")
        XCTAssertTrue(waitFor { clipboard.string == expected }, "Copy includes the entire file after scrolling")
    }

    func testIssue197KeyboardExtendsTheSelectedWord() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad hardware keyboard")
        openDiff(.light)
        let window = app.windows.firstMatch
        window.typeKey(.shift, modifierFlags: [])
        let code = app.cells["diff-line-5"].staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "group")).firstMatch
        XCTAssertTrue(code.exists)
        let word = code.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
        word.withOffset(CGVector(dx: 35, dy: 0)).press(forDuration: 0.8)
        XCTAssertTrue(waitFor { app.menuItems["Copy"].exists || app.buttons["Copy"].exists })
        let clipboard = UIPasteboard.general
        clipboard.string = "Before Copy"
        defer { clipboard.string = nil }
        window.typeKey(.rightArrow, modifierFlags: [.shift])
        window.typeKey("c", modifierFlags: [.command])
        XCTAssertTrue(waitFor { clipboard.string == "group " }, "Shift-right includes the first space after the word")
    }

    func testIssue197ScrollingAndTappingACodeRow() throws {
        openDiff(.light)
        let first = app.cells["diff-line-4"]
        XCTAssertTrue(first.isHittable)
        let table = app.tables.containing(.cell, identifier: first.identifier).firstMatch
        let finger = table.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.65))
        let end = finger.withOffset(CGVector(dx: 0, dy: -first.frame.height * 15))
        finger.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.3)
        XCTAssertTrue(waitFor { !first.isHittable }, "Scrolling moves the first row off screen")
        XCTAssertFalse(app.buttons["inline-composer-send"].exists)
        XCTAssertFalse(app.menuItems["Copy"].exists || app.buttons["Copy"].exists, "A quick swipe does not select")
        // A fling can leave different rows visible on the two devices. Tap one in the middle of the viewport.
        let code = table.cells.matching(NSPredicate(format: "identifier BEGINSWITH %@", "diff-line-"))
        let viewport = table.frame.intersection(app.windows.firstMatch.frame)
        let later = try XCTUnwrap(code.allElementsBoundByIndex.first { row in
            abs(row.frame.midY - viewport.midY) < viewport.height / 8 && row.isHittable
        })
        app.waitForStill(later)
        later.tap()
        XCTAssertTrue(app.buttons["inline-composer-send"].waitForExistence(timeout: 5), "A tap opens the comment box")
        let field = app.descendants(matching: .any)["inline-composer-field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        type("Draft", into: field)
        XCTAssertTrue(waitFor { field.value as? String == "Draft" })
    }

    private func copyAcrossRows(_ appearance: XCUIDevice.Appearance) {
        openDiff(appearance)
        let group = app.cells["diff-line-5"]
        let closingBrace = app.cells["diff-line-7"]
        XCTAssertTrue(group.isHittable && closingBrace.isHittable)
        let clipboard = UIPasteboard.general
        clipboard.string = "Before Copy"
        defer { clipboard.string = nil }

        // Measure from the code's leading edge so the hit points follow the gutter as numbers grow.
        let font = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let column = ("M" as NSString).size(withAttributes: [.font: font]).width
        let code = group.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "group")).firstMatch
        XCTAssertTrue(code.exists)
        let codeX = code.frame.minX - group.frame.minX
        let start = group.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: codeX + 4.5 * column, dy: 0))
        let end = closingBrace.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: codeX + 1.5 * column, dy: 0))
        start.press(forDuration: 0.8, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)

        let menuItem = app.menuItems["Copy"].firstMatch
        let button = app.buttons["Copy"].firstMatch
        let hasCopy = waitFor { menuItem.exists || button.exists }
        let theme = appearance == .light ? "light" : "dark"
        recordScreenshot("issue-197-\(theme)")
        XCTAssertTrue(hasCopy, "Dragging from group through the closing brace offers Copy")
        XCTAssertFalse(app.keyboards.firstMatch.exists, "Selecting read-only code leaves the keyboard hidden")
        XCTAssertFalse(app.buttons["inline-composer-send"].exists)
        (menuItem.exists ? menuItem : button).tap()
        let expected = "group  = \"deploy\"\n  member = \"member_1\"\n}"
        checkClipboard(expected)
    }

    /// XCTest runs in a separate process. Check the system clipboard by pasting into a local fixture draft.
    private func checkClipboard(_ expected: String) {
        let field = app.descendants(matching: .any)["inline-composer-field"].firstMatch
        let table = app.tables.containing(.cell, identifier: "diff-line-4").firstMatch
        let rows = table.cells.matching(NSPredicate(format: "identifier BEGINSWITH %@", "diff-line-"))
        let viewport = table.frame.intersection(app.windows.firstMatch.frame)
        let row = rows.allElementsBoundByIndex.first {
            abs($0.frame.midY - viewport.midY) < viewport.height / 8 && $0.isHittable
        }
        guard let row else {
            XCTFail("No visible row to open the fixture draft")
            return
        }
        row.tap()
        if !field.waitForExistence(timeout: 1) {
            row.tap()
        }
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.press(forDuration: 0.8)
        let menu = app.menuItems["Paste"].firstMatch
        let button = app.buttons["Paste"].firstMatch
        XCTAssertTrue(waitFor { menu.exists || button.exists }, "The fixture draft offers Paste")
        (menu.exists ? menu : button).tap()
        XCTAssertTrue(waitFor { field.value as? String == expected }, "Pasted \(field.value ?? "nothing")")
    }

    private func openDiff(_ appearance: XCUIDevice.Appearance) {
        var arguments = ["-PRHubPaired", "-PRHubLongDiff", "-prhubAlertsDeclined", "YES"]
        if appearance == .light { arguments.append("-Focus197") }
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
