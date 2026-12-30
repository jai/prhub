import XCTest

/// On the iPad, the risk explanation in Key lines must support a partial selection across wrapped rows (#184).
@MainActor
final class PRKitIssue184TextSelectionUITests: PRHubUITestCase {
    func testIssue184DraggingTheSelectionHandleAcrossWrappedLines() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Reported on iPad")
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch(
            ["-PRHubPaired", "-prhubAlertsDeclined", "YES",
             "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"],
            appearance: .light
        )
        app.openPR("Show a retry button when checkout fails")
        let review = app.buttons["pr-review-changes"]
        XCTAssertTrue(app.reveal(review))
        review.tap()
        XCTAssertTrue(app.buttons["key-lines-context-100"].waitForExistence(timeout: 5))

        let words = "A retry can pay twice if the server doesn't ignore repeats."
        let summary = app.descendants(matching: .any)["key-lines-summary"].firstMatch
        let paragraph = summary.descendants(matching: .any).matching(
            NSPredicate(format: "label == %@ OR value == %@", words, words)
        ).firstMatch
        XCTAssertTrue(paragraph.waitForExistence(timeout: 5), "the risk explanation in the side panel")

        let font = UIFont.preferredFont(
            forTextStyle: .footnote, compatibleWith: UITraitCollection(preferredContentSizeCategory: .accessibilityMedium)
        )
        let textBounds = displayedTextBounds(paragraph)
        XCTAssertGreaterThan(textBounds.height, font.lineHeight * 1.5, "the paragraph must wrap")
        let firstWordEnd = ("A retry" as NSString).size(withAttributes: [.font: font]).width
        let window = app.windows.firstMatch
        let origin = window.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: textBounds.minX - window.frame.minX, dy: textBounds.minY - window.frame.minY)
        )
        // Select "retry", then move its trailing handle down to the end of the last wrapped row.
        origin.withOffset(CGVector(dx: firstWordEnd - 12, dy: font.lineHeight / 2)).press(forDuration: 0.8)
        recordScreenshot("issue-184-before-drag")
        XCTAssertTrue(editMenuItem("Copy").waitForExistence(timeout: 5), "the native selection menu")

        let handle = origin.withOffset(CGVector(dx: firstWordEnd, dy: font.lineHeight + 5))
        // A stock UITextView on iPad has the same touch offset during XCTest's handle drag. End below the final
        // visual row (where the trailing handle is grabbed), rather than treating the touch as the caret position.
        let lastLine = origin.withOffset(
            CGVector(dx: firstWordEnd + 15, dy: textBounds.height + 55)
        )
        handle.press(forDuration: 0.05, thenDragTo: lastLine, withVelocity: .slow, thenHoldForDuration: 0.2)
        recordScreenshot("issue-184-after-drag")
        let copy = editMenuItem("Copy")
        XCTAssertTrue(copy.waitForExistence(timeout: 5), "the selection menu returns after moving the handle")
        copy.tap()

        // Paste inside the same app so the assertion observes what the native selection actually copied.
        app.go(to: .search)
        let field = app.textFields["prhub-search-field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.press(forDuration: 0.8)
        let paste = editMenuItem("Paste")
        XCTAssertTrue(paste.waitForExistence(timeout: 5))
        paste.tap()
        let selected = try XCTUnwrap(field.value as? String)
        XCTAssertTrue(selected.hasPrefix("retry"), "the selection starts at the chosen word: \(selected)")
        XCTAssertTrue(selected.contains("repeats"), "dragging reaches the last visual row: \(selected)")
        XCTAssertLessThan(selected.count, words.count, "Copy selects a range rather than the whole paragraph")
    }

    func testIssue184MarkdownDescriptionSelectionCrossesWrappedLines() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Reported on iPad")
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch(
            ["-PRHubPaired", "-prhubAlertsDeclined", "YES", "-PRHubTraceAnimations",
             "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"],
            appearance: .light
        )
        app.openPR("Show a retry button when checkout fails")
        // This fixture's Markdown has both a bold span and inline code, as a real PR description does.
        let words = "When a payment fails, checkout now shows Try again instead of a dead end. "
            + "The retry calls retryPayment, which the server treats as the same payment."
        let paragraph = app.descendants(matching: .any).matching(
            NSPredicate(format: "label == %@ OR value == %@", words, words)
        ).firstMatch
        XCTAssertTrue(app.reveal(paragraph), "the Markdown description paragraph")

        let font = UIFont.preferredFont(
            forTextStyle: .footnote, compatibleWith: UITraitCollection(preferredContentSizeCategory: .accessibilityMedium)
        )
        XCTAssertGreaterThan(paragraph.frame.height, font.lineHeight * 1.5, "the description must wrap")
        let firstWordEnd = ("When a payment" as NSString).size(withAttributes: [.font: font]).width
        let origin = paragraph.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: firstWordEnd - 24, dy: font.lineHeight / 2)).press(forDuration: 0.8)
        recordScreenshot("issue-184-markdown-before-drag")
        XCTAssertTrue(editMenuItem("Copy").waitForExistence(timeout: 5), "the native selection menu")

        let handle = origin.withOffset(CGVector(dx: firstWordEnd, dy: font.lineHeight + 5))
        let lastLine = origin.withOffset(
            CGVector(dx: firstWordEnd + 15, dy: paragraph.frame.height + 55)
        )
        handle.press(forDuration: 0.05, thenDragTo: lastLine, withVelocity: .slow, thenHoldForDuration: 0.2)
        recordScreenshot("issue-184-markdown-after-drag")
        let copy = editMenuItem("Copy")
        XCTAssertTrue(copy.waitForExistence(timeout: 5), "the selection menu returns after moving the handle")
        let field = app.textFields["prhub-search-field"].firstMatch
        traceIssue208("Markdown Copy and Paste") {
            copy.tap()
            app.go(to: .search)
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            field.tap()
            field.press(forDuration: 0.8)
            let paste = editMenuItem("Paste")
            XCTAssertTrue(paste.waitForExistence(timeout: 5))
            paste.tap()
        }
        let selected = try XCTUnwrap(field.value as? String)
        XCTAssertTrue(selected.hasPrefix("payment"), "the selection starts at the chosen word: \(selected)")
        XCTAssertTrue(selected.contains("Try again") && selected.contains("retryPayment"), "plain copy spans the Markdown runs")
        XCTAssertLessThan(selected.count, words.count, "Copy selects a range")
    }

    /// SwiftUI's Label accessibility frame contains the empty marker column and extends around the text.
    /// The native UITextView reports the actual text bounds. For the baseline's Label, start from the visible
    /// risk heading's icon and inset at the fixture's Accessibility Medium text size.
    private func displayedTextBounds(_ paragraph: XCUIElement) -> CGRect {
        let frame = paragraph.frame
        if paragraph.elementType == .textView {
            return frame
        }
        let icon = app.images["key-lines-summary-risk"].firstMatch
        XCTAssertTrue(icon.exists, "the risk heading's icon aligns with the body text column")
        let left = icon.frame.maxX + 9
        let top = icon.frame.maxY + 7
        let padding: CGFloat = 16
        return CGRect(x: left, y: top, width: frame.maxX - left - padding, height: frame.maxY - top - padding)
    }

    /// The edit menu, as distinct from a screen's own Copy button.
    private func editMenuItem(_ title: String) -> XCUIElement {
        let item = app.menuItems[title].firstMatch
        if item.waitForExistence(timeout: 3) {
            return item
        }
        let menuButton = app.menus.buttons[title].firstMatch
        if menuButton.exists {
            return menuButton
        }
        return app.buttons.matching(
            NSPredicate(format: "label == %@ AND identifier != %@", title, "key-line-note-copy")
        ).firstMatch
    }
}
