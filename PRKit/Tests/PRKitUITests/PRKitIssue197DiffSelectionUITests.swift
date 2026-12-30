import XCTest

/// The PRKit UI plan runs this fixture on both iPhone and iPad. Use the actual edit menu and pasteboard.
@MainActor
final class PRKitIssue197DiffSelectionUITests: PRHubUITestCase {
    private var column: CGFloat {
        // The diff sign occupies one monospaced column, rounded up to a whole point.
        app.cells["diff-line-5"].staticTexts["+"].frame.width
    }

    func testIssue197PointerDragOnIPad() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad pointer")
        copyAcrossRows(.light, pointer: true)
    }

    func testIssue197PointerDoubleClickSelectsTheWord() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad pointer")
        openDiff(.light)
        let window = app.windows.firstMatch
        window.typeKey(.shift, modifierFlags: [])
        let group = app.cells["diff-line-5"]
        let code = group.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "group")).firstMatch
        let start = code.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
        let word = start.withOffset(CGVector(dx: 4 * column, dy: 0))
        word.doubleClick()
        XCTAssertFalse(app.buttons["inline-composer-send"].exists)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        recordScreenshot("issue-197-double-click")
        XCTAssertFalse(app.menuItems["Copy"].exists || app.buttons["Copy"].exists)
        word.rightClick()
        XCTAssertTrue(waitFor { app.menuItems["Copy"].exists || app.buttons["Copy"].exists })
        XCTAssertFalse(app.keyboards.firstMatch.exists, "A secondary click leaves read-only code without a keyboard")
        recordScreenshot("issue-197-secondary-click")
        let copy = app.menuItems["Copy"].firstMatch
        (copy.exists ? copy : app.buttons["Copy"]).tap()
        checkClipboard("group")
    }

    func testIssue197SingleClickStillOpensTheComposer() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad pointer")
        openDiff(.light)
        app.cells["diff-line-5"].coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).click()
        XCTAssertTrue(app.buttons["inline-composer-send"].waitForExistence(timeout: 5))
    }

    func testIssue197PointerCanClickTheGutterAfterSelection() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad pointer")
        openDiff(.light)
        let row = app.cells["diff-line-5"]
        let code = row.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "group")).firstMatch
        let start = code.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
        start.withOffset(CGVector(dx: 4 * column, dy: 0)).doubleClick()
        let number = row.staticTexts["Line 2"]
        let selected = CGRect(
            x: code.frame.minX + 3 * column, y: code.frame.minY, width: column * 3, height: row.frame.height
        )
        XCTAssertTrue(hasSelectionTint(in: selected, screenshot: XCUIScreen.main.screenshot().image))
        number.click()
        XCTAssertTrue(waitFor { !self.hasSelectionTint(in: selected, screenshot: XCUIScreen.main.screenshot().image) })
        number.click()
        XCTAssertTrue(app.buttons["inline-composer-send"].waitForExistence(timeout: 5))
    }

    func testIssue197EmptyPointerSelectionReleasesFocus() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad pointer")
        openDiff(.light)
        let blank = app.cells["diff-line-8"]
        blank.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleClick()
        XCTAssertFalse(app.menuItems["Copy"].exists)
        app.windows.firstMatch.typeKey("a", modifierFlags: [.command])
        app.cells["diff-line-5"].tap()
        XCTAssertTrue(app.buttons["inline-composer-send"].waitForExistence(timeout: 5))
    }

    func testIssue197PointerMovesTheTrailingHandle() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad pointer")
        openDiff(.light)
        let row = app.cells["diff-line-5"]
        let code = row.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "group")).firstMatch
        let line = code.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
        line.withOffset(CGVector(dx: 4 * column, dy: 0)).doubleClick()
        let copy = app.menuItems["Copy"].firstMatch
        let handle = line.withOffset(CGVector(dx: 7 * column, dy: row.frame.height * 0.8))
        // Keep the same grip height. Moving up by the handle offset would select the row above.
        let end = handle.withOffset(CGVector(dx: 12 * column, dy: 0))
        handle.click(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertTrue(waitFor { copy.exists || app.buttons["Copy"].exists })
        (copy.exists ? copy : app.buttons["Copy"]).tap()
        checkClipboard("group  = \"deploy\"")
    }

    func testIssue197AdjustBothHandlesAndCopy() {
        openDiff(.light)
        let group = app.cells["diff-line-5"]
        let word = group.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "group")).firstMatch
        let line = word.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
        let height = group.frame.height
        let start = line.withOffset(CGVector(dx: 2 * column, dy: 0))
        start.withOffset(CGVector(dx: 2 * column, dy: 0)).press(forDuration: 0.8)
        let copy = app.menuItems["Copy"].firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        // Scroll the selection out of view and back. A misplaced handle would change what the next drag copies.
        let table = app.tables.containing(.cell, identifier: group.identifier).firstMatch
        table.swipeUp(velocity: .fast)
        XCTAssertTrue(waitFor { !group.isHittable })
        app.waitForStill(table)
        table.swipeDown(velocity: .fast)
        let first = app.cells["diff-line-4"]
        let header = app.buttons["file-header-0"]
        app.waitForStill(table)
        // A fast return can leave the first rows partly under the sticky header.
        if first.frame.minY < header.frame.maxY - 1 {
            table.swipeDown(velocity: .fast)
            app.waitForStill(table)
        }
        XCTAssertTrue(waitFor { first.isHittable && first.frame.minY >= header.frame.maxY - 1 })
        app.waitForStill(group)
        recordScreenshot("issue-197-returned")
        let screenshot = XCUIScreen.main.screenshot().image
        let frame = word.frame
        let leading = frame.minX + 2 * column
        let top = CGRect(x: leading - column, y: frame.minY - height, width: 2 * column, height: height)
        let middle = CGRect(x: leading + column, y: frame.minY, width: 3 * column, height: height)
        let bottom = top.offsetBy(dx: 5 * column, dy: 2 * height)
        for region in [top, middle, bottom] {
            XCTAssertTrue(hasSelectionTint(in: region, screenshot: screenshot), "Selection is visible above reused rows")
        }
        let left = start.withOffset(CGVector(dx: 0, dy: -height * 0.8))
        let before = left.withOffset(CGVector(dx: -3 * column, dy: -height))
        left.press(forDuration: 0.05, thenDragTo: before, withVelocity: .slow, thenHoldForDuration: 0.3)
        recordScreenshot("issue-197-leading")
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        let right = start.withOffset(CGVector(dx: 5 * column, dy: height * 0.8))
        let after = right.withOffset(CGVector(dx: 15 * column, dy: height))
        right.press(forDuration: 0.05, thenDragTo: after, withVelocity: .slow, thenHoldForDuration: 0.3)
        recordScreenshot("issue-197-trailing")
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        copy.tap()
        checkClipboard("resource \"access_membership\" \"member_1\" {\n  group  = \"deploy\"\n  member = \"member_1\"")
    }

    func testIssue197TapDismissesSelectionAndMenu() {
        openDiff(.light)
        let group = app.cells["diff-line-5"]
        group.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).press(forDuration: 0.8)
        let copy = app.menuItems["Copy"].firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        XCTAssertTrue(app.menuItems["Select All"].exists)
        XCTAssertFalse(app.menuItems["Cut"].exists || app.menuItems["Paste"].exists)
        let other = app.cells["diff-line-14"]
        other.tap()
        XCTAssertTrue(waitFor { !copy.exists })
        XCTAssertFalse(app.buttons["inline-composer-send"].exists)
        recordScreenshot("issue-197-cleared")
        other.tap()
        XCTAssertTrue(app.buttons["inline-composer-send"].waitForExistence(timeout: 5))
    }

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
        XCTAssertFalse(app.keyboards.firstMatch.exists, "Selection leaves the iPad keyboard hidden")
        recordScreenshot("issue-197-keyboard")
        window.typeKey("a", modifierFlags: [.command])
        let table = app.tables.containing(.cell, identifier: first.identifier).firstMatch
        table.swipeUp(velocity: .fast)
        XCTAssertTrue(waitFor { !first.isHittable }, "The first selected row has left the viewport")
        app.waitForStill(table)
        recordScreenshot("issue-197-selection-after-reuse")
        let clipboard = UIPasteboard.general
        clipboard.string = "Before Copy"
        defer { clipboard.string = nil }
        window.typeKey("c", modifierFlags: [.command])

        checkClipboard(members, in: table)
    }

    func testIssue197SelectAllAfterScrollingAcrossFiles() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad hardware keyboard")
        openDiff(.light, title: "Give every team access to staging")
        let window = app.windows.firstMatch
        window.typeKey(.shift, modifierFlags: [])
        let first = app.cells["diff-line-4"]
        let table = app.tables.containing(.cell, identifier: first.identifier).firstMatch
        table.swipeUp(velocity: .fast)
        XCTAssertTrue(waitFor { !first.isHittable })
        app.waitForStill(table)
        let group = try visibleGroup(in: table)
        group.press(forDuration: 0.8)
        XCTAssertTrue(waitFor { app.menuItems["Copy"].exists || app.buttons["Copy"].exists })
        window.typeKey("a", modifierFlags: [.command])
        let clipboard = UIPasteboard.general
        clipboard.string = "Before Copy"
        defer { clipboard.string = nil }
        window.typeKey("c", modifierFlags: [.command])
        let expected = Array(repeating: members, count: 3).joined(separator: "\n")
        checkClipboard(expected, in: table, checkEnds: true)
    }

    func testIssue197HeldDragScrollsPastTheTopOfTheViewport() throws {
        openDiff(.light)
        let first = app.cells["diff-line-4"]
        let table = app.tables.containing(.cell, identifier: first.identifier).firstMatch
        table.swipeUp(velocity: .fast)
        XCTAssertTrue(waitFor { !first.isHittable })
        app.waitForStill(table)
        let header = app.buttons["file-header-0"]
        // The grip can move off screen during the drag. Track a row near the top by its stable identifier.
        let top = header.frame.maxY
        let rows = table.cells.matching(NSPredicate(format: "identifier BEGINSWITH 'diff-line-'"))
        let visible = try XCTUnwrap(rows.allElementsBoundByIndex.first { $0.frame.minY >= top && $0.isHittable })
        let reference = app.cells[visible.identifier]
        let before = reference.frame.minY
        let start = try visibleGroup(in: table)
        let origin = start.screenPoint
        // The code label can move between the snapshot and the synthesized gesture.
        // Anchor the destination to the pinned header, eight points into the code.
        let edge = header.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 1))
            .withOffset(CGVector(dx: origin.x - header.frame.minX, dy: 8))
        NSLog("EDGE197 before %.3f id=%@ y=%.1f header=%.1f height=%.1f start=%.1f end=%.1f", Date().timeIntervalSince1970, visible.identifier, before, header.frame.maxY, header.frame.height, origin.y, edge.screenPoint.y)
        start.press(forDuration: 0.8, thenDragTo: edge, withVelocity: .slow, thenHoldForDuration: 1.2)
        XCTAssertTrue(waitFor { app.menuItems["Copy"].exists || app.buttons["Copy"].exists })
        NSLog("EDGE197 after %.3f y=%.1f header=%.1f height=%.1f first=%d", Date().timeIntervalSince1970, reference.frame.minY, header.frame.maxY, header.frame.height, first.isHittable ? 1 : 0)
        XCTAssertTrue(first.isHittable || reference.frame.minY > before + 2 * header.frame.height,
                      "Holding at the edge scrolls up")
        recordScreenshot("issue-197-edge-drag")
    }

    func testIssue197HoldingTheTrailingHandleScrollsDown() {
        openDiff(.light)
        let row = app.cells["diff-line-5"]
        let table = app.tables.containing(.cell, identifier: row.identifier).firstMatch
        let code = row.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "group")).firstMatch
        let line = code.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
        line.withOffset(CGVector(dx: 4 * column, dy: 0)).press(forDuration: 0.8)
        XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: 5))
        let grip = line.withOffset(CGVector(dx: 7 * column, dy: row.frame.height * 0.8))
        let controls = app.buttons["pr-review-approve"]
        let edge = grip.withOffset(CGVector(dx: 0, dy: controls.frame.minY - grip.screenPoint.y - row.frame.height))
        grip.press(forDuration: 0.05, thenDragTo: edge, withVelocity: .fast, thenHoldForDuration: 1.2)
        XCTAssertTrue(waitFor { !row.isHittable }, "Dragging the handle beyond the last visible rows scrolls down")
        XCTAssertTrue(waitFor { app.menuItems["Copy"].exists || app.buttons["Copy"].exists })
        recordScreenshot("issue-197-edge-handle")
        app.waitForStill(table)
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
        checkClipboard("group ")
    }

    func testIssue197ScrollingAndTappingACodeRow() {
        openDiff(.light)
        let first = app.cells["diff-line-4"]
        XCTAssertTrue(first.isHittable)
        let table = app.tables.containing(.cell, identifier: first.identifier).firstMatch
        // A swipe can start on the line numbers, outside the selectable code.
        let gutter = table.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.65))
        let number = first.staticTexts["Line 1"].frame
        let finger = gutter.withOffset(CGVector(dx: number.midX - table.frame.minX, dy: 0))
        let end = finger.withOffset(CGVector(dx: 0, dy: -first.frame.height * 15))
        finger.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.3)
        XCTAssertTrue(waitFor { !first.isHittable }, "Scrolling moves the first row off screen")
        XCTAssertFalse(app.buttons["inline-composer-send"].exists)
        XCTAssertFalse(app.menuItems["Copy"].exists || app.buttons["Copy"].exists, "A quick swipe does not select")
        // A fling can leave different rows visible on the two devices. Tap one in the middle of the viewport.
        app.waitForStill(table)
        middleOfDiff(table).tap()
        XCTAssertTrue(app.buttons["inline-composer-send"].waitForExistence(timeout: 5), "A tap opens the comment box")
        let field = app.descendants(matching: .any)["inline-composer-field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "A draft still shows the keyboard")
        recordScreenshot("issue-197-draft")
        type("Draft", into: field)
        XCTAssertTrue(waitFor { field.value as? String == "Draft" })

        // With the draft open, a swipe on the code above the keyboard must still scroll.
        app.waitForStill(table)
        let visible = table.frame.intersection(app.windows.firstMatch.frame)
        let start = table.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.27))
        let endOfSwipe = start.withOffset(CGVector(dx: 0, dy: visible.height * 0.25))
        let before = first.frame.minY
        start.press(forDuration: 0.05, thenDragTo: endOfSwipe, withVelocity: .fast, thenHoldForDuration: 0.3)
        XCTAssertTrue(waitFor { first.isHittable || first.frame.minY > before }, "A draft leaves the table scrollable")
    }

    func testIssue197ScrollFromFileHeader() {
        openDiff(.light)
        let first = app.cells["diff-line-4"]
        let header = app.buttons["file-header-0"]
        XCTAssertTrue(header.isHittable)
        let start = header.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = start.withOffset(CGVector(dx: 0, dy: -header.frame.height * 1.5))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.3)
        XCTAssertTrue(waitFor { !first.isHittable }, "A swipe on the pinned file header must scroll the code")
        XCTAssertTrue(header.isHittable)
        XCTAssertFalse(app.menuItems["Copy"].exists)
    }

    func testIssue197ScrollFromHunkHeader() {
        openDiff(.light)
        let first = app.cells["diff-line-4"]
        let header = app.cells["diff-line-3"]
        XCTAssertTrue(header.isHittable)
        let start = header.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = start.withOffset(CGVector(dx: 0, dy: -header.frame.height * 3))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.3)
        XCTAssertTrue(waitFor { !first.isHittable }, "The hunk header scrolls with the code")
    }

    func testIssue197ScrollFromCommentCard() {
        // Use the long fixture so there is room to scroll on a 13-inch iPad too.
        openDiff(.light)
        let first = app.cells["diff-line-4"]
        app.cells["diff-line-14"].tap()
        let field = app.descendants(matching: .any)["inline-composer-field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        type("Check this line", into: field)
        app.buttons["inline-composer-send"].tap()
        let card = app.staticTexts["Check this line"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        app.waitForStill(card)
        let start = card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = start.withOffset(CGVector(dx: 0, dy: -first.frame.height * 8))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.3)
        XCTAssertTrue(waitFor { !first.isHittable }, "Dragging a pending comment scrolls the diff")
    }
}

private extension PRKitIssue197DiffSelectionUITests {
    func visibleGroup(in table: XCUIElement) throws -> XCUICoordinate {
        let groups = table.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "group  ="))
        let viewport = table.frame.intersection(app.windows.firstMatch.frame)
        let code = try XCTUnwrap(groups.allElementsBoundByIndex.first { group in
            group.frame.midY > viewport.midY && group.frame.midY < viewport.maxY && group.isHittable
        })
        // A partly occluded top row can be hittable while the header covers the code.
        let start = code.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
        return start.withOffset(CGVector(dx: 2 * code.frame.height, dy: 0))
    }

    var members: String {
        (1 ... 30).map { member in
            "resource \"access_membership\" \"member_\(member)\" {\n  group  = \"deploy\"\n  member = \"member_\(member)\"\n}\n"
        }.joined(separator: "\n")
    }

    func copyAcrossRows(_ appearance: XCUIDevice.Appearance, pointer: Bool = false) {
        openDiff(appearance)
        let group = app.cells["diff-line-5"]
        let closingBrace = app.cells["diff-line-7"]
        XCTAssertTrue(group.isHittable && closingBrace.isHittable)
        let clipboard = UIPasteboard.general
        clipboard.string = "Before Copy"
        defer { clipboard.string = nil }

        // Measure from the code's leading edge so the hit points follow the gutter as numbers grow.
        let code = group.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "group")).firstMatch
        XCTAssertTrue(code.exists)
        XCTAssertEqual(code.label, "group  = \"deploy\"")
        XCTAssertTrue(group.staticTexts["Line 2"].exists, "The line number remains available to VoiceOver")
        let codeX = code.frame.minX - group.frame.minX
        // A mouse selects from the clicked character. A held finger first selects the enclosing word.
        let startColumn: CGFloat = pointer ? 3.75 : 4.5
        let start = group.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: codeX + startColumn * column, dy: 0))
        let end = closingBrace.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: codeX + 1.5 * column, dy: 0))
        if pointer {
            start.click(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        } else {
            start.press(forDuration: 0.8, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        }

        let copy = app.menuItems["Copy"].firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 5), "Dragging through the closing brace offers Copy")
        let theme = pointer ? "pointer" : (appearance == .light ? "light" : "dark")
        recordScreenshot("issue-197-\(theme)")
        copy.tap()
        XCTAssertFalse(app.keyboards.firstMatch.exists, "Selecting read-only code leaves the keyboard hidden")
        XCTAssertFalse(app.buttons["inline-composer-send"].exists)
        let prefix = pointer ? "oup" : "group"
        let expected = "\(prefix)  = \"deploy\"\n  member = \"member_1\"\n}"
        checkClipboard(expected)
    }

    /// The test runner is a separate app. Read back the system clipboard through Paste in an unsent draft.
    func checkClipboard(_ expected: String, in table: XCUIElement? = nil, checkEnds: Bool = false) {
        let field = app.descendants(matching: .any)["inline-composer-field"].firstMatch
        let row = table.map(middleOfDiff) ?? app.cells["diff-line-4"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        // Copy preserves the range. The first tap clears it and the second opens the draft.
        row.tap()
        XCTAssertFalse(field.exists)
        row.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.press(forDuration: 0.8)
        let menu = app.menuItems["Paste"].firstMatch
        let button = app.buttons["Paste"].firstMatch
        XCTAssertTrue(waitFor { menu.exists || button.exists }, "The fixture draft offers Paste")
        (menu.exists ? menu : button).tap()
        if checkEnds {
            XCTAssertTrue(waitFor { (field.value as? String)?.isEmpty == false })
            let pasted = field.value as? String ?? ""
            XCTAssertEqual(pasted.utf16.count, expected.utf16.count)
            let lines = pasted.split(separator: "\n")
            let source = expected.split(separator: "\n")
            XCTAssertEqual(lines.first, source.first)
            XCTAssertEqual(lines.last, source.last)
            return
        }
        XCTAssertTrue(waitFor { field.value as? String == expected }, "Pasted \(field.value ?? "nothing")")
    }

    /// The fixture draws black code on pale green. Only the selection adds blue inside these three regions.
    func hasSelectionTint(in region: CGRect, screenshot: UIImage) -> Bool {
        guard let image = screenshot.cgImage else { return false }
        let scale = CGFloat(image.width) / app.frame.width
        let crop = region.applying(CGAffineTransform(scaleX: scale, y: scale)).integral
        guard let sample = image.cropping(to: crop) else { return false }
        let size = 12
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        return pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: size, height: size, bitsPerComponent: 8,
                bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(sample, in: CGRect(x: 0, y: 0, width: size, height: size))
            let rgb = buffer.bindMemory(to: UInt8.self)
            return stride(from: 0, to: rgb.count, by: 4).contains { Int(rgb[$0 + 2]) - Int(rgb[$0]) > 25 }
        }
    }

    func middleOfDiff(_ table: XCUIElement) -> XCUICoordinate {
        let viewport = table.frame.intersection(app.windows.firstMatch.frame)
        let top = table.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
        return top.withOffset(CGVector(dx: viewport.midX - table.frame.minX, dy: viewport.midY - table.frame.minY))
    }

    func openDiff(_ appearance: XCUIDevice.Appearance, title: String = "Give the deploy team access to staging") {
        app.launch(["-PRHubPaired", "-PRHubLongDiff", "-prhubAlertsDeclined", "YES"], appearance: appearance)
        let row = app.staticTexts[title]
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
