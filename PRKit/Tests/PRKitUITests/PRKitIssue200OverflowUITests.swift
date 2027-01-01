import XCTest

@MainActor
final class PRKitIssue200OverflowUITests: PRHubUITestCase {
    func testIssue200KeepsTypedReviewText() {
        let field = openReview(largeText: false, inDiff: false)
        let keyboard = app.keyboards.firstMatch
        for letter in ["a", "b"] {
            let key = keyboard.keys.matching(NSPredicate(format: "label ==[c] %@", letter)).firstMatch
            XCTAssertTrue(key.waitForExistence(timeout: 3))
            key.tap()
        }
        keyboard.keys["space"].tap()
        field.typeText("\"x\"")
        field.typeText(" -- ")
        let draft = field.value as? String
        print("Issue 200 \(UIDevice.current.model) review: \(draft ?? "<missing>")")
        XCTAssertEqual(draft, "ab \"x\" -- ")
    }

    func testIssue200PasteAfterWord() {
        let field = openReview(largeText: false, inDiff: false)
        defer { UIPasteboard.general.string = nil }
        field.typeKey(.shift, modifierFlags: [])
        field.typeText("a")
        paste("x", into: field)
        XCTAssertEqual(field.value as? String, "ax")
    }

    func testIssue200PasteInsideWord() {
        let field = openReview(largeText: false, inDiff: false)
        defer { UIPasteboard.general.string = nil }
        // The simulator can drop the first hardware key after launch.
        field.typeKey(.shift, modifierFlags: [])
        field.typeText("ab")
        field.typeKey(.leftArrow, modifierFlags: [])
        paste("foo(bar)", into: field)
        XCTAssertEqual(field.value as? String, "afoo(bar)b")
    }

    private func paste(_ text: String, into field: XCUIElement) {
        UIPasteboard.general.string = text
        field.typeKey("v", modifierFlags: [.command])
    }

    func testIssue200PasteAndScroll() throws {
        try checkOverflow(largeText: false)
    }

    func testIssue200LargeTextInLandscape() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Landscape iPad")
        try checkOverflow(largeText: true)
    }

    func testIssue200LargeTextInLandscapeDiff() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Landscape iPad")
        try checkOverflow(largeText: true, inDiff: true)
    }

    func testIssue200PhonePasteKeepsCaretVisible() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone")
        try checkOverflow(largeText: false, pasteForty: true)
    }

    private func openReview(largeText: Bool, inDiff: Bool) -> XCUIElement {
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = pad ? .landscapeLeft : .portrait
        var arguments = ["-PRHubPaired", "-prhubAlertsDeclined", "YES"]
        if largeText {
            arguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXL"]
        }
        app.launch(arguments, appearance: .light)
        app.openPR("Show a retry button when checkout fails")
        if inDiff {
            let diff = app.buttons["pr-files-changed"].firstMatch
            XCTAssertTrue(diff.waitForExistence(timeout: 10))
            diff.tap()
            XCTAssertTrue(app.buttons["file-header-0"].waitForExistence(timeout: 10))
        }
        let request = app.buttons["pr-review-request-changes"].firstMatch
        let field = app.textFields["inline-composer-field"].firstMatch
        let send = app.buttons["inline-composer-send"].firstMatch
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(request.waitForExistence(timeout: 10))
        // The diff's review bar stays below the code. Only the PR page needs scrolling.
        if !inDiff {
            XCTAssertTrue(app.reveal(request))
        }
        request.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        app.waitForStill(keyboard)
        app.waitForStill(send)
        return field
    }

    private func checkOverflow(largeText: Bool, inDiff: Bool = false, pasteForty: Bool = false) throws {
        let field = openReview(largeText: largeText, inDiff: inDiff)
        let send = app.buttons["inline-composer-send"].firstMatch
        let keyboard = app.keyboards.firstMatch
        let initialHeight = field.frame.height
        let heading = app.staticTexts["pr-request-changes-heading"].firstMatch
        if inDiff {
            XCTAssertTrue(heading.waitForExistence(timeout: 5))
            recordScreenshot("overflow-diff-large-empty")
            XCTAssertLessThan(initialHeight, 2 * heading.frame.height, "The empty box is one line high")
        }
        let lastNumber = pasteForty ? 39 : (inDiff ? 15 : 14)
        let lines = ["First review line"] + (2 ... lastNumber).map { "\($0)" } + ["Last review line"]
        let draft = lines.joined(separator: "\n")
        UIPasteboard.general.string = draft
        defer { UIPasteboard.general.string = nil }
        field.press(forDuration: 0.8)
        let paste = app.menuItems["Paste"].firstMatch
        let pasteButton = app.buttons["Paste"].firstMatch
        var action: XCUIElement?
        XCTAssertTrue(waitFor {
            if paste.exists {
                action = paste
            } else if pasteButton.exists {
                action = pasteButton
            }
            return action != nil
        }, "The edit menu offers Paste")
        try XCTUnwrap(action).tap()
        XCTAssertTrue(waitFor { field.value as? String == draft })
        _ = waitFor { send.frame.maxY <= keyboard.frame.minY && send.isHittable }
        app.waitForStill(send)
        let before = field.frame
        XCTAssertGreaterThan(before.height, initialHeight)
        if pasteForty {
            let ends = try visibleEnds(in: before, named: "overflow-phone-forty-paste")
            print("Overflow 40 pasted", before, send.frame, keyboard.frame, ends)
            XCTAssertTrue(ends.last && !ends.first, "Paste must keep the last line visible before any swipe")
            XCTAssertTrue(send.isHittable && app.buttons["Cancel"].isHittable)
            XCTAssertLessThanOrEqual(send.frame.maxY, keyboard.frame.minY)
            return
        }
        let label = inDiff ? "diff-large" : (largeText ? "large" : "regular")
        // The diff hides the navigation bar when the keyboard comes up.
        let top = inDiff ? heading.frame.maxY : app.navigationBars.firstMatch.frame.maxY
        try checkScrolling(field: field, before: before, draft: draft, label: label, top: top)
        if UIDevice.current.userInterfaceIdiom == .phone {
            try checkFortyLines(field: field, draft: draft, cappedHeight: before.height)
        }
    }

    private func checkScrolling(field: XCUIElement, before: CGRect, draft: String, label: String, top: CGFloat) throws {
        let send = app.buttons["inline-composer-send"].firstMatch
        let cancel = app.buttons["Cancel"]
        let keyboard = app.keyboards.firstMatch
        let pasted = try visibleEnds(in: before, named: "overflow-\(label)-pasted")
        let button = send.frame
        let bottom = keyboard.frame.minY
        let cancelFrame = cancel.frame
        let controlsVisible = send.isHittable && cancel.isHittable && button.maxY <= bottom && cancelFrame.maxY <= bottom
        print("Overflow \(label), controls visible \(controlsVisible), Cancel \(cancelFrame)")
        print("Overflow \(label) editor \(before), Send \(button), visible band \(top)...\(bottom), text \(pasted)")
        let first = try scrollToEnd(field, send: send, start: before, button: button, label: label, first: true)
        let last = try scrollToEnd(field, send: send, start: before, button: button, label: label, first: false)
        print("Overflow first \(first), last \(last)")
        XCTAssertTrue(app.windows.firstMatch.frame.contains(before), "The editor extends beyond the window")
        XCTAssertTrue(controlsVisible && send.isHittable && cancel.isHittable, "Cancel and Submit must remain tappable")
        XCTAssertGreaterThanOrEqual(before.minY, top - 1, "The editor clears the heading or navigation bar")
        assertStill(field.frame, before, "The page stayed still while scrolling to the last line")
        assertStill(send.frame, button, "Submit stayed in place")
        XCTAssertTrue(pasted.last && !pasted.first, "Paste keeps the insertion point visible")
        XCTAssertTrue(first.first && !first.last, "Scrolling up must reveal only the first line")
        XCTAssertTrue(last.last && !last.first, "Scrolling down must reveal only the last line")
        XCTAssertEqual(field.value as? String, draft)
    }

    private func scrollToEnd(
        _ field: XCUIElement, send: XCUIElement, start: CGRect, button: CGRect, label: String, first: Bool
    ) throws -> (first: Bool, last: Bool) {
        let end = first ? "first" : "last"
        var visible = (first: false, last: false)
        for _ in 0 ..< 4 {
            if first {
                field.swipeDown(velocity: .fast)
            } else {
                field.swipeUp(velocity: .fast)
            }
            app.waitForStill(send)
            let frame = field.frame
            assertStill(frame, start, "The page stayed still while scrolling to the \(end) line")
            assertStill(send.frame, button, "Submit stayed in place")
            visible = try visibleEnds(in: frame, named: "overflow-\(label)-\(end)")
            if first ? visible.first : visible.last {
                break
            }
        }
        return visible
    }

    /// XCTest can round the same third of a point differently between accessibility snapshots.
    private func assertStill(_ current: CGRect, _ original: CGRect, _ message: String) {
        XCTAssertEqual(current.minX, original.minX, accuracy: 0.001, message)
        XCTAssertEqual(current.minY, original.minY, accuracy: 0.001, message)
        XCTAssertEqual(current.maxX, original.maxX, accuracy: 0.001, message)
        XCTAssertEqual(current.maxY, original.maxY, accuracy: 0.001, message)
    }

    private func checkFortyLines(field: XCUIElement, draft: String, cappedHeight: CGFloat) throws {
        let send = app.buttons["inline-composer-send"].firstMatch
        let cancel = app.buttons["Cancel"]
        let keyboard = app.keyboards.firstMatch
        let more = (16 ... 39).map { "\($0)" } + ["Last review line"]
        let extra = "\n" + more.joined(separator: "\n")
        type(extra, into: field)
        app.waitForStill(send)
        let frame = field.frame
        let ends = try visibleEnds(in: frame, named: "overflow-phone-forty")
        print("Overflow 40 lines, editor \(frame), Send \(send.frame), keyboard \(keyboard.frame)")
        XCTAssertEqual(field.value as? String, draft + extra, "All 40 lines remain in the draft")
        XCTAssertEqual(frame.height, cappedHeight, accuracy: 1, "The editor stopped growing")
        XCTAssertTrue(ends.last && !ends.first, "The last line stays visible while typing")
        XCTAssertTrue(keyboard.exists && send.frame.maxY <= keyboard.frame.minY)
        XCTAssertTrue(send.isHittable && cancel.isHittable, "Cancel and Submit remain tappable at 40 lines")
    }

    /// Only the two end lines reach this far across the field. Inspect the rendered field,
    /// since the accessibility value contains every line even when it is scrolled away.
    private func visibleEnds(in bounds: CGRect, named name: String) throws -> (first: Bool, last: Bool) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)

        // Landscape PNGs store portrait pixels with an orientation tag. UIImage.draw applies it
        // before we sample the editor, so the same pixels appear in the attachment and the check.
        let image = try XCTUnwrap(UIImage(data: screenshot.pngRepresentation))
        let screen = app.frame
        let frame = bounds.offsetBy(dx: -screen.minX, dy: -screen.minY)
        let crop = UIGraphicsImageRenderer(size: frame.size).image { _ in
            image.draw(in: CGRect(x: -frame.minX, y: -frame.minY, width: screen.width, height: screen.height))
        }
        let editor = try XCTUnwrap(crop.cgImage)
        let scale = CGFloat(editor.width) / frame.width
        let height = CGFloat(editor.height)
        func hasInk(at fraction: CGFloat) throws -> Bool {
            let band = CGRect(x: 66 * scale, y: height * fraction, width: 35 * scale, height: height * 0.28)
            let crop = try XCTUnwrap(editor.cropping(to: band.integral))
            let size = 32
            var pixels = [UInt8](repeating: 0, count: size * size)
            return try pixels.withUnsafeMutableBytes { buffer in
                let context = try XCTUnwrap(CGContext(
                    data: buffer.baseAddress, width: size, height: size, bitsPerComponent: 8,
                    bytesPerRow: size, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
                ))
                context.draw(crop, in: CGRect(x: 0, y: 0, width: size, height: size))
                let samples = buffer.bindMemory(to: UInt8.self)
                return (Int(samples.max() ?? 0) - Int(samples.min() ?? 0)) > 80
            }
        }
        return try (hasInk(at: 0.03), hasInk(at: 0.69))
    }
}
