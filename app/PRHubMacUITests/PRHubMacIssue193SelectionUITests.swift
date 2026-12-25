import AppKit
import XCTest

@MainActor
final class PRHubMacIssue193SelectionUITests: PRHubMacUITestCase {
    private func openPR() {
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-PRHubAskState", "active", "-PRHubPaired"]
        app.launch()
        let card = app.buttons.matching(
            NSPredicate(format: "label CONTAINS %@", "Show a retry button when checkout fails")
        ).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 30))
        app.activate()
        card.click()
        XCTAssertTrue(app.buttons["pr-review-changes"].waitForExistence(timeout: 15))
    }

    private func openDiff() {
        openPR()
        app.buttons["pr-review-changes"].click()
        let line = app.buttons["key-line-src/checkout/CheckoutError.tsx:RIGHT:9"].firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 15))
        line.click()
        XCTAssertTrue(app.buttons["key-line-note-add"].waitForExistence(timeout: 10))
    }

    private func text(_ fragment: String) -> XCUIElement {
        let element = app.staticTexts.matching(
            NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", fragment, fragment)
        ).firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: 10), fragment)
        return element
    }

    private func dragAndCopy(_ start: XCUICoordinate, _ end: XCUICoordinate, name: String) -> String {
        start.click(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
        let picture = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
        return copySelection()
    }

    private func copySelection() -> String {
        let board = NSPasteboard.general
        board.clearContents()
        app.typeKey("c", modifierFlags: .command)
        for _ in 0 ..< 20 {
            if let value = board.string(forType: .string) {
                return value
            }
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.05))
        }
        return ""
    }

    func testIssue193DiffAcrossCodeRows() {
        openDiff()
        let first = text("setRetrying(true)")
        let last = text("setRetrying(false)")
        let copied = dragAndCopy(
            first.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 28, dy: 0)),
            last.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 175, dy: 0)),
            name: "Issue193-diff"
        )
        XCTAssertTrue(copied.contains("await retryPayment(order.id);"), copied)
        XCTAssertTrue(copied.contains("setRetrying(false);"), copied)
        XCTAssertTrue(copied.contains("\n"), copied)
        let composer = app.descendants(matching: .any)["inline-composer-field"].firstMatch
        XCTAssertFalse(composer.waitForExistence(timeout: NSEvent.doubleClickInterval + 0.5))

        let word = first.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 65, dy: 0))
        word.doubleClick()
        XCTAssertEqual(copySelection(), "setRetrying")
        XCUIElement.perform(withKeyModifiers: .shift) {
            last.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 175, dy: 0)).click()
        }
        let extended = copySelection()
        XCTAssertTrue(extended.hasPrefix("setRetrying(true);"), extended)
        XCTAssertTrue(extended.contains("await retryPayment(order.id);"), extended)
        app.typeKey("a", modifierFlags: .command)
        let wholeDiff = copySelection()
        XCTAssertTrue(wholeDiff.contains("import { useState }"), String(wholeDiff.prefix(200)))
        XCTAssertTrue(wholeDiff.contains("export async function retryPayment(orderId)"))
        XCTAssertFalse(wholeDiff.contains("Add to review"))
    }

    func testIssue193ComposerAcrossLines() {
        openDiff()
        app.buttons["key-line-note-add"].click()
        let field = app.descendants(matching: .any)["inline-composer-field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        app.typeKey("a", modifierFlags: .command)
        let fixture = "first line\nsecond line\nthird line"
        let board = NSPasteboard.general
        board.clearContents()
        XCTAssertTrue(board.setString(fixture, forType: .string))
        app.typeKey("v", modifierFlags: .command)
        for _ in 0 ..< 30 {
            if field.value as? String == fixture {
                break
            }
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.1))
        }
        XCTAssertEqual(field.value as? String, fixture)
        let origin = field.coordinate(withNormalizedOffset: .zero)
        let copied = dragAndCopy(
            origin.withOffset(CGVector(dx: 3, dy: 9)),
            origin.withOffset(CGVector(dx: 100, dy: 43)),
            name: "Issue193-composer"
        )
        XCTAssertTrue(copied.contains("second line\nthird"), copied)
        XCTAssertTrue(copied.contains("line\nsecond"), copied)
        app.typeKey("a", modifierFlags: .command)
        XCTAssertEqual(copySelection(), fixture)
    }

    func testIssue193AskAnswerAcrossWrappedLines() {
        openPR()
        app.buttons["pr-ask"].click()
        let answer = text("reuses the original cart")
        let copied = dragAndCopy(
            answer.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.2)),
            answer.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.8)),
            name: "Issue193-answer"
        )
        XCTAssertTrue(copied.contains("original cart"), copied)
        XCTAssertTrue(copied.contains("cached outcome"), copied)
    }

    func testIssue193RiskAcrossWrappedLines() {
        openDiff()
        let risk = text("A retry can pay twice")
        let copied = dragAndCopy(
            risk.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.25)),
            risk.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.75)),
            name: "Issue193-risk"
        )
        XCTAssertTrue(copied.contains("pay twice"), copied)
        XCTAssertTrue(copied.contains("ignore repeats"), copied)
    }

    func testIssue193DescriptionAcrossWrappedLines() {
        openPR()
        let description = text("When a payment fails")
        let page = app.scrollViews.containing(.button, identifier: "pr-review-changes").firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 5))
        page.scroll(byDeltaX: 0, deltaY: -650)
        XCTAssertTrue(description.wait(for: \.isHittable, toEqual: true, timeout: 5))
        let copied = dragAndCopy(
            description.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.2)),
            description.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.8)),
            name: "Issue193-description"
        )
        XCTAssertTrue(copied.contains("checkout now"), copied)
        XCTAssertTrue(copied.contains("retryPayment"), copied)
    }
}
