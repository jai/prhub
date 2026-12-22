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
        XCTAssertGreaterThan(paragraph.frame.height, font.lineHeight * 1.5, "the paragraph must wrap")
        let firstWordEnd = ("A retry" as NSString).size(withAttributes: [.font: font]).width
        let origin = paragraph.coordinate(withNormalizedOffset: .zero)
        // Select "retry", then move its trailing handle down into the next wrapped row.
        origin.withOffset(CGVector(dx: firstWordEnd - 12, dy: font.lineHeight / 2)).doubleTap()
        let copy = app.descendants(matching: .any).matching(
            NSPredicate(format: "label == 'Copy' AND (elementType == %d OR elementType == %d)",
                        XCUIElement.ElementType.menuItem.rawValue, XCUIElement.ElementType.button.rawValue)
        ).firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 5), "the native selection menu")
        recordScreenshot("issue-184-before-drag")

        let handle = origin.withOffset(CGVector(dx: firstWordEnd, dy: font.lineHeight + 5))
        let nextLine = origin.withOffset(CGVector(dx: paragraph.frame.width * 0.65, dy: font.lineHeight * 1.5))
        handle.press(forDuration: 0.05, thenDragTo: nextLine, withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertTrue(copy.waitForExistence(timeout: 5), "the selection menu returns after moving the handle")
        recordScreenshot("issue-184-after-drag")
        copy.tap()

        // Paste inside the same app so the assertion observes what the native selection actually copied.
        app.go(to: .search)
        let field = app.textFields["prhub-search-field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.press(forDuration: 0.8)
        let paste = app.descendants(matching: .any).matching(
            NSPredicate(format: "label == 'Paste' AND (elementType == %d OR elementType == %d)",
                        XCUIElement.ElementType.menuItem.rawValue, XCUIElement.ElementType.button.rawValue)
        ).firstMatch
        XCTAssertTrue(paste.waitForExistence(timeout: 5))
        paste.tap()
        let selected = try XCTUnwrap(field.value as? String)
        XCTAssertTrue(selected.hasPrefix("retry"), "the selection starts at the chosen word: \(selected)")
        XCTAssertTrue(selected.contains("server"), "dragging crosses into the later row: \(selected)")
        XCTAssertLessThan(selected.count, words.count, "Copy selects a range rather than the whole paragraph")
    }
}
