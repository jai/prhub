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

    /// Trace only: the same tests with the reveal as it was before the fix.
    private var traceArguments: [String] = []

    override func tearDownUI() {
        dumpIdleTrace("tear down")
    }

    func testIssue200PasteAfterWordBaseline() {
        traceArguments = ["-PRHubIssue200AnimatedKeyboardReveal"]
        testIssue200PasteAfterWord()
    }

    func testIssue200PasteInsideWordBaseline() {
        traceArguments = ["-PRHubIssue200AnimatedKeyboardReveal"]
        testIssue200PasteInsideWord()
    }

    // Trace only: the visible change. The box opens low on the page, the keyboard covers it, and keyboardDidShow's
    // reveal scrolls it up: animated before the fix, at once after it. Recorded on a Simulator, 10 fps frames.
    func testIssue200ProofLandscapeBaseline() {
        traceArguments = ["-PRHubIssue200AnimatedKeyboardReveal"]
        proofBoxUnderKeyboard(landscape: true)
    }

    func testIssue200ProofLandscape() {
        proofBoxUnderKeyboard(landscape: true)
    }

    func testIssue200ProofLargeTextBaseline() {
        traceArguments = ["-PRHubIssue200AnimatedKeyboardReveal"]
        proofBoxUnderKeyboard(landscape: false)
    }

    func testIssue200ProofLargeText() {
        proofBoxUnderKeyboard(landscape: false)
    }

    private func proofBoxUnderKeyboard(landscape: Bool) {
        XCUIDevice.shared.orientation = landscape ? .landscapeLeft : .portrait
        var arguments = ["-PRHubPaired", "-prhubAlertsDeclined", "YES", "-PRHubTraceIdle"] + traceArguments
        if !landscape {
            arguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXL"]
        }
        app.launch(arguments, appearance: .light)
        app.openPR("Show a retry button when checkout fails")
        let request = app.buttons["pr-review-request-changes"]
        let send = app.buttons["inline-composer-send"]
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(request.waitForExistence(timeout: 10))
        // app.reveal needs room clear of the bars that iPhone landscape doesn't have.
        for _ in 0 ..< 6 {
            guard !app.holdsOnceStill(request, { request.exists && request.isHittable }) else { break }
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(request.isHittable)
        // Bring the row low on the screen, so the box opens where the keyboard will be.
        let window = app.windows.firstMatch.frame
        let lift = window.height * 0.78 - request.frame.midY
        if lift > 8 {
            let start = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: lift)),
                        withVelocity: .slow, thenHoldForDuration: 0.5)
            app.waitForStill(request)
        }
        print("Issue 200 proof row before tap", request.frame, "window", window)
        Thread.sleep(forTimeInterval: 1)
        request.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        print("Issue 200 proof send at keyboard", send.frame, "keyboard", keyboard.frame)
        app.waitForStill(send)
        print("Issue 200 proof send settled", send.frame, "keyboard", keyboard.frame)
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertLessThanOrEqual(send.frame.maxY, keyboard.frame.minY + 1)
    }

    func testIssue200PasteAfterWord() {
        let field = openReview(largeText: false, inDiff: false)
        defer { UIPasteboard.general.string = nil }
        settles("Shift") { field.typeKey(.shift, modifierFlags: []) }
        settles("typing") { field.typeText("a") }
        settles("Paste") { paste("x", into: field) }
        XCTAssertEqual(field.value as? String, "ax")
        settlesForTearDown()
    }

    func testIssue200PasteInsideWord() {
        let field = openReview(largeText: false, inDiff: false)
        defer { UIPasteboard.general.string = nil }
        // The simulator can drop the first hardware key after launch.
        settles("Shift") { field.typeKey(.shift, modifierFlags: []) }
        settles("typing") { field.typeText("ab") }
        settles("Left Arrow") { field.typeKey(.leftArrow, modifierFlags: []) }
        settles("Paste") { paste("foo(bar)", into: field) }
        XCTAssertEqual(field.value as? String, "afoo(bar)b")
        settlesForTearDown()
    }

    private func paste(_ text: String, into field: XCUIElement) {
        UIPasteboard.general.string = text
        field.typeKey("v", modifierFlags: [.command])
    }

    /// XCTest waits up to a minute for the app to idle on either side of an action, then goes on. On an iPad a
    /// hardware key swaps the keyboard for its bar and back, and an animation started during that never let the app
    /// idle again (jai/prhub#200). Time the actions themselves so the test catches it even when the words are right.
    private func settles(_ step: String, _ action: () -> Void) {
        let start = ProcessInfo.processInfo.systemUptime
        action()
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, 30, "The review must idle after \(step)")
    }

    /// The tear-down's first step, the launch appearance again, waits for the app to idle after the last key.
    private func settlesForTearDown() {
        settles("the last key") { XCUIDevice.shared.appearance = .light }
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
        var arguments = ["-PRHubPaired", "-prhubAlertsDeclined", "YES", "-PRHubTraceIdle"] + traceArguments
        if largeText {
            arguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXL"]
        }
        app.launch(arguments, appearance: .light)
        app.openPR("Show a retry button when checkout fails")
        if inDiff {
            let diff = app.buttons["pr-files-changed"]
            XCTAssertTrue(app.reveal(diff))
            diff.tap()
            XCTAssertTrue(app.buttons["file-header-0"].waitForExistence(timeout: 10))
        }
        let request = app.buttons["pr-review-request-changes"]
        let field = app.descendants(matching: .any)["inline-composer-field"].firstMatch
        let send = app.buttons["inline-composer-send"]
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(request.waitForExistence(timeout: 10))
        XCTAssertTrue(app.reveal(request))
        request.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        app.waitForStill(keyboard)
        app.waitForStill(send)
        dumpIdleTrace("review open")
        return field
    }

    private func checkOverflow(largeText: Bool, inDiff: Bool = false, pasteForty: Bool = false) throws {
        let field = openReview(largeText: largeText, inDiff: inDiff)
        let send = app.buttons["inline-composer-send"]
        let keyboard = app.keyboards.firstMatch
        let initialHeight = field.frame.height
        let heading = app.staticTexts["pr-request-changes-heading"].firstMatch
        if inDiff {
            XCTAssertTrue(heading.waitForExistence(timeout: 5))
            recordScreenshot("overflow-diff-large-empty")
            print("Overflow diff empty", field.frame, heading.frame, send.frame, keyboard.frame)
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
        XCTAssertTrue(waitFor { paste.exists || pasteButton.exists }, "The edit menu offers Paste")
        (paste.exists ? paste : pasteButton).tap()
        XCTAssertTrue(waitFor { field.value as? String == draft })
        _ = waitFor { send.frame.maxY <= keyboard.frame.minY && send.isHittable }
        app.waitForStill(send)
        XCTAssertGreaterThan(field.frame.height, initialHeight)
        if inDiff {
            let cancel = app.buttons["Cancel"]
            recordScreenshot("overflow-diff-large-pasted")
            print("Overflow diff 16 lines", field.frame, send.frame, cancel.frame, keyboard.frame)
            XCTAssertGreaterThanOrEqual(field.frame.minY, heading.frame.maxY)
            XCTAssertTrue(app.windows.firstMatch.frame.contains(field.frame))
            XCTAssertTrue(send.isHittable && cancel.isHittable)
            XCTAssertLessThanOrEqual(max(send.frame.maxY, cancel.frame.maxY), keyboard.frame.minY)
            return
        }
        if pasteForty {
            let ends = try visibleEnds(in: field, named: "overflow-phone-forty-paste")
            print("Overflow 40 pasted", field.frame, send.frame, keyboard.frame, ends)
            XCTAssertTrue(ends.last && !ends.first, "Paste must keep the last line visible before any swipe")
            XCTAssertTrue(send.isHittable && app.buttons["Cancel"].isHittable)
            XCTAssertLessThanOrEqual(send.frame.maxY, keyboard.frame.minY)
            return
        }
        let before = field.frame
        let label = largeText ? "large" : "regular"
        try checkScrolling(field: field, draft: draft, label: label)
        if UIDevice.current.userInterfaceIdiom == .phone {
            try checkFortyLines(field: field, draft: draft, cappedHeight: before.height)
        }
    }

    private func checkScrolling(field: XCUIElement, draft: String, label: String) throws {
        let send = app.buttons["inline-composer-send"]
        let cancel = app.buttons["Cancel"]
        let keyboard = app.keyboards.firstMatch
        let pasted = try visibleEnds(in: field, named: "overflow-\(label)-pasted")
        let before = field.frame
        let button = send.frame
        let top = app.navigationBars.firstMatch.frame.maxY
        let bottom = keyboard.frame.minY
        let controlsVisible = send.isHittable && cancel.isHittable && button.maxY <= bottom && cancel.frame.maxY <= bottom
        print("Overflow 15 lines, controls visible \(controlsVisible), Cancel \(cancel.frame)")
        print("Overflow \(label) editor \(before), Send \(button), visible band \(top)...\(bottom), text \(pasted)")
        let first = try scrollToEnd(field, send: send, label: label, first: true)
        let last = try scrollToEnd(field, send: send, label: label, first: false)
        print("Overflow first \(first), last \(last), frame \(field.frame)")
        XCTAssertTrue(app.windows.firstMatch.frame.contains(before), "The editor extends beyond the window")
        XCTAssertTrue(controlsVisible && send.isHittable && cancel.isHittable, "Cancel and Submit must remain tappable")
        XCTAssertGreaterThanOrEqual(before.minY, top - 1, "The editor fits above the keyboard")
        assertStill(field.frame, before, "The page stayed still while scrolling to the last line")
        assertStill(send.frame, button, "Submit stayed in place")
        XCTAssertTrue(pasted.last && !pasted.first, "Paste keeps the insertion point visible")
        XCTAssertTrue(first.first && !first.last, "Scrolling up must reveal only the first line")
        XCTAssertTrue(last.last && !last.first, "Scrolling down must reveal only the last line")
        XCTAssertEqual(field.value as? String, draft)
    }

    private func scrollToEnd(
        _ field: XCUIElement, send: XCUIElement, label: String, first: Bool
    ) throws -> (first: Bool, last: Bool) {
        let start = field.frame
        let button = send.frame
        let end = first ? "first" : "last"
        var visible = (first: false, last: false)
        for _ in 0 ..< 4 {
            if first {
                field.swipeDown(velocity: .fast)
            } else {
                field.swipeUp(velocity: .fast)
            }
            app.waitForStill(send)
            assertStill(field.frame, start, "The page stayed still while scrolling to the \(end) line")
            assertStill(send.frame, button, "Submit stayed in place")
            visible = try visibleEnds(in: field, named: "overflow-\(label)-\(end)")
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
        let send = app.buttons["inline-composer-send"]
        let cancel = app.buttons["Cancel"]
        let keyboard = app.keyboards.firstMatch
        let more = (16 ... 39).map { "\($0)" } + ["Last review line"]
        let extra = "\n" + more.joined(separator: "\n")
        type(extra, into: field)
        app.waitForStill(send)
        let ends = try visibleEnds(in: field, named: "overflow-phone-forty")
        print("Overflow 40 lines, editor \(field.frame), Send \(send.frame), keyboard \(keyboard.frame)")
        XCTAssertEqual(field.value as? String, draft + extra, "All 40 lines remain in the draft")
        XCTAssertEqual(field.frame.height, cappedHeight, accuracy: 1, "The editor stopped growing")
        XCTAssertTrue(ends.last && !ends.first, "The last line stays visible while typing")
        XCTAssertTrue(keyboard.exists && send.frame.maxY <= keyboard.frame.minY)
        XCTAssertTrue(send.isHittable && cancel.isHittable, "Cancel and Submit remain tappable at 40 lines")
    }

    /// Only the two end lines reach this far across the field. Inspect the rendered field,
    /// since the accessibility value contains every line even when it is scrolled away.
    private func visibleEnds(in field: XCUIElement, named name: String) throws -> (first: Bool, last: Bool) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)

        // Landscape PNGs store portrait pixels with an orientation tag. UIImage.draw applies it
        // before we sample the editor, so the same pixels appear in the attachment and the check.
        let image = try XCTUnwrap(UIImage(data: screenshot.pngRepresentation))
        let screen = app.frame
        let frame = field.frame.offsetBy(dx: -screen.minX, dy: -screen.minY)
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
