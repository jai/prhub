import AppKit
import XCTest

@MainActor
final class PRHubMacIssue200OverflowUITests: PRHubMacUITestCase {
    private func openReview(substitutions: Bool = false) -> XCUIElement {
        let defaults = substitutions ? [
            "-NSAutomaticQuoteSubstitutionEnabled", "YES",
            "-NSAutomaticDashSubstitutionEnabled", "YES",
            "-NSAutomaticCapitalizationEnabled", "YES",
            "-NSAutomaticPeriodSubstitutionEnabled", "YES",
            "-NSAutomaticTextReplacementEnabled", "YES",
            "-NSAutomaticSpellingCorrectionEnabled", "YES",
        ] : []
        app.launchArguments = defaults + [
            "-ApplePersistenceIgnoreState", "YES", "-PRHubAppearance", "light",
            "-PRHubPaired", "-PRHubSlowReview", "-PRHubCountReviewSubmissions",
        ]
        app.launch()
        let card = app.buttons.matching(
            NSPredicate(format: "identifier == 'list-pr-row' AND label BEGINSWITH 'Open, acme/web#412, '")
        ).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 30))
        app.activate()
        card.click()
        let request = app.buttons["pr-review-request-changes"].firstMatch
        XCTAssertTrue(request.waitForExistence(timeout: 15))
        request.click()
        let field = app.descendants(matching: .any)["inline-composer-field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        return field
    }

    func testIssue200TypingStartsWithoutAClick() {
        let field = openReview(substitutions: true)
        app.typeText("ab")
        app.typeText(" \"x\"")
        app.typeText(" -- ")
        let draft = field.value as? String
        print("Issue 200 Mac review: \(draft ?? "<missing>")")
        XCTAssertEqual(draft, "ab \"x\" -- ")
    }

    func testIssue200DoubleSpaceStaysLiteral() {
        let field = openReview(substitutions: true)
        app.typeText("a")
        app.typeKey(" ", modifierFlags: [])
        app.typeKey(" ", modifierFlags: [])
        app.typeText("b")
        XCTAssertEqual(field.value as? String, "a  b")
    }

    func testIssue200PasteAfterWord() {
        let field = openReview(substitutions: true)
        defer { NSPasteboard.general.clearContents() }
        app.typeText("a")
        paste("x", into: field)
        XCTAssertEqual(field.value as? String, "ax")
    }

    func testIssue200PasteInsideWord() {
        let field = openReview(substitutions: true)
        defer { NSPasteboard.general.clearContents() }
        app.typeText("ab")
        field.typeKey(.leftArrow, modifierFlags: [])
        paste("foo(bar)", into: field)
        XCTAssertEqual(field.value as? String, "afoo(bar)b")
    }

    private func paste(_ text: String, into field: XCUIElement) {
        // AppKit adds smart paste metadata only for a word selection.
        let source = NSTextView(frame: .zero)
        source.smartInsertDeleteEnabled = true
        source.string = text
        source.selectAll(nil)
        source.selectionGranularity = .selectByWord
        source.copy(nil)
        field.typeKey("v", modifierFlags: [.command])
    }

    func testIssue200PasteAndScroll() throws {
        let field = openReview()
        field.click()
        let send = app.buttons["inline-composer-send"].firstMatch
        let cancel = app.buttons["Cancel"].firstMatch
        let lines = ["First review line"] + (2 ... 14).map { "\($0)" } + ["Last review line"]
        let draft = lines.joined(separator: "\n")
        let clipboard = NSPasteboard.general
        clipboard.clearContents()
        defer { clipboard.clearContents() }
        let styled = NSAttributedString(string: draft, attributes: [.foregroundColor: NSColor.red])
        let range = NSRange(location: 0, length: styled.length)
        let rich = try styled.data(from: range, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        XCTAssertTrue(clipboard.setData(rich, forType: .rtf))
        XCTAssertTrue(clipboard.setString(draft, forType: .string))
        field.typeKey("v", modifierFlags: [.command])
        let pastedDraft = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", draft), object: field)
        wait(for: [pastedDraft], timeout: 5)
        picture("overflow-mac-pasted")
        let viewport = app.scrollViews["review-editor-viewport"].firstMatch
        let bounds = viewport.exists ? viewport : field
        let pasted = try visibleEnds(in: bounds)
        let before = bounds.frame
        let button = send.frame
        let controlsVisible = send.isHittable && cancel.isHittable
        bounds.scroll(byDeltaX: 0, deltaY: 240)
        picture("overflow-mac-first")
        let first = try visibleEnds(in: bounds)
        let firstFrame = bounds.frame
        bounds.scroll(byDeltaX: 0, deltaY: -240)
        picture("overflow-mac-last")
        let last = try visibleEnds(in: bounds)
        print("Overflow \(pasted), first \(first), last \(last), frames \(before), \(firstFrame), \(bounds.frame)")
        XCTAssertTrue(app.windows.firstMatch.frame.contains(before), "The editor extends beyond the window")
        XCTAssertTrue(controlsVisible && send.isHittable && cancel.isHittable, "Cancel and Submit must remain tappable")
        XCTAssertTrue(app.windows.firstMatch.frame.contains(button), "Submit is outside the window")
        XCTAssertEqual(firstFrame, before, "The page stayed still while scrolling to the first line")
        XCTAssertEqual(bounds.frame, before, "The page stayed still while scrolling to the last line")
        XCTAssertEqual(send.frame, button)
        XCTAssertTrue(pasted.last && !pasted.first, "Paste must reveal only the last line")
        XCTAssertTrue(first.first && !first.last, "Scrolling up must reveal only the first line")
        XCTAssertTrue(last.last && !last.first, "Scrolling down must reveal only the last line")
        XCTAssertEqual(field.value as? String, draft)
        let toggle = app.buttons["pr-review-request-changes"].firstMatch
        toggle.click()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        toggle.click()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, draft, "The reopened review keeps its draft")
        for action in ["approve", "comment", "request-changes"] {
            app.buttons["pr-review-\(action)"].firstMatch.click()
            XCTAssertEqual(field.value as? String, draft, "The draft survives switching to \(action)")
        }
        let page = app.buttons["pr-review-changes"].firstMatch
        let pageY = page.frame.minY
        page.scroll(byDeltaX: 0, deltaY: -120)
        XCTAssertLessThan(page.frame.minY, pageY, "Scrolling outside the editor still moves the page")
    }

    func testIssue200ReturnAndSubmit() {
        let field = openReview()
        field.typeText("First line")
        field.typeKey(.return, modifierFlags: [])
        field.typeText("Second line")
        picture("overflow-mac-return")
        XCTAssertEqual(field.value as? String, "First line\nSecond line")
        field.typeKey("z", modifierFlags: [.command])
        XCTAssertNotEqual(field.value as? String, "First line\nSecond line", "Undo changes the draft")
        field.typeKey("z", modifierFlags: [.command, .shift])
        XCTAssertEqual(field.value as? String, "First line\nSecond line", "Redo restores the draft")
        field.typeKey(.return, modifierFlags: [.command])
        let toast = app.descendants(matching: .any)["pr-review-toast-words"].firstMatch
        XCTAssertTrue(toast.waitForExistence(timeout: 5), "Command-Return submits the fixture review")
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        let count = app.staticTexts["pr-fixture-review-submissions"].firstMatch
        XCTAssertTrue(count.waitForExistence(timeout: 5))
        XCTAssertEqual(count.value as? String, "1", "Exactly one review reached the fixture")
    }

    private func picture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Only the two end lines reach this far across the field. Inspect the rendered field,
    /// since the accessibility value contains every line even when it is scrolled away.
    private func visibleEnds(in field: XCUIElement) throws -> (first: Bool, last: Bool) {
        let screenshot = field.screenshot()
        #if os(macOS)
            let image = try XCTUnwrap(screenshot.image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        #else
            let image = try XCTUnwrap(screenshot.image.cgImage)
        #endif
        let scale = CGFloat(image.width) / field.frame.width
        let height = CGFloat(image.height)
        func hasInk(at fraction: CGFloat) throws -> Bool {
            let band = CGRect(x: 66 * scale, y: height * fraction, width: 35 * scale, height: height * 0.28)
            let crop = try XCTUnwrap(image.cropping(to: band.integral))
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
