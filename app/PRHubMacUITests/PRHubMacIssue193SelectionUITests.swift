import AppKit
import XCTest

@MainActor
final class PRHubMacIssue193SelectionUITests: PRHubMacUITestCase {
    private func openPR(withComment: Bool = false) {
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-PRHubAskState", "active", "-PRHubPaired", "-PRHubIssue193"]
        if withComment {
            app.launchArguments.append("-PRHubIssue193Comment")
        }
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
        // The chat bar sits above the bottom edge of the key-lines scroller. Reveal the path
        // before clicking so the bar cannot intercept the click on a short display.
        let panel = app.scrollViews.containing(.button, identifier: line.identifier).firstMatch
        if panel.exists, line.frame.maxY > panel.frame.maxY {
            panel.scroll(byDeltaX: 0, deltaY: -panel.frame.height * 0.5)
        }
        XCTAssertTrue(line.wait(for: \.isHittable, toEqual: true, timeout: 5))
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

    private func point(_ element: XCUIElement, _ x: CGFloat, _ y: CGFloat = 0.5) -> XCUICoordinate {
        element.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }

    private func codePoint(_ element: XCUIElement, columns: CGFloat) -> XCUICoordinate {
        // The code font is monospaced. Use the rendered row height to scale the offsets with the user's font.
        point(element, 0).withOffset(CGVector(dx: columns * element.frame.height, dy: 0))
    }

    private func acrossBlocks(_ first: String, _ last: String, name: String) -> String {
        let start = text(first)
        let end = text(last)
        XCTAssertTrue(start.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(end.wait(for: \.isHittable, toEqual: true, timeout: 5))
        let sameView = start.label.contains(last) || (start.value as? String)?.contains(last) == true
        return dragAndCopy(
            point(start, 0.02, sameView ? 0.08 : 0.5),
            point(sameView ? start : end, 0.94, sameView ? 0.92 : 0.5),
            name: name
        )
    }

    private func revealDescription() {
        let page = app.scrollViews.containing(.button, identifier: "pr-review-changes").firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 5))
        page.scroll(byDeltaX: 0, deltaY: -page.frame.height * 1.3)
        XCTAssertTrue(text("When a payment fails").wait(for: \.isHittable, toEqual: true, timeout: 5))
    }

    private func checksHeader() -> XCUIElement {
        openPR()
        let header = app.buttons["checks-header"]
        let page = app.scrollViews.containing(.button, identifier: "pr-review-changes").firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 5))
        page.scroll(byDeltaX: 0, deltaY: -page.frame.height * 1.3)
        XCTAssertTrue(header.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "checks-header").count, 1)
        return header
    }

    private func waitForSingleClick() {
        RunLoop.current.run(until: Date.now.addingTimeInterval(NSEvent.doubleClickInterval + 0.3))
    }

    private func expectValue(_ value: String, of element: XCUIElement, line: UInt = #line) {
        let predicate = NSPredicate(format: "value == %@", value)
        let change = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [change], timeout: 5), .completed, line: line)
    }

    func testIssue193SelectingFoldTextDoesNotToggleIt() {
        let header = checksHeader()
        let word = point(header, 0).withOffset(CGVector(dx: 85, dy: 0))
        word.doubleClick()
        waitForSingleClick()
        XCTAssertEqual(header.value as? String, "collapsed")
        XCTAssertEqual(copySelection(), "required")
        word.click()
        waitForSingleClick()
        XCTAssertEqual(header.value as? String, "collapsed", "Clearing the selection must not open the fold")
        word.click()
        expectValue("open", of: header)
    }

    func testIssue193ClickingAFoldKeepsTheReviewComposerFocused() {
        openPR()
        app.buttons["pr-review-comment"].click()
        let field = app.descendants(matching: .any)["inline-composer-field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        // Digits keep automatic capitalization from changing the first keystroke.
        app.typeKey("1", modifierFlags: [])
        expectValue("1", of: field)
        let page = app.scrollViews.containing(.button, identifier: "pr-review-changes").firstMatch
        page.scroll(byDeltaX: 0, deltaY: -page.frame.height * 1.3)
        let header = app.buttons["checks-header"]
        XCTAssertTrue(header.wait(for: \.isHittable, toEqual: true, timeout: 5))
        point(header, 0.8).click()
        expectValue("open", of: header)
        app.typeKey("2", modifierFlags: [])
        expectValue("12", of: field)
    }

    func testIssue193SelectingCheckNameDoesNotOpenItsURL() {
        let header = checksHeader()
        header.click()
        expectValue("open", of: header)
        let checks = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Checkout regression"))
        let check = checks.firstMatch
        XCTAssertTrue(check.waitForExistence(timeout: 5))
        XCTAssertTrue(check.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(checks.count, 1)
        let word = point(check, 0).withOffset(CGVector(dx: 55, dy: 0))
        word.doubleClick()
        waitForSingleClick()
        XCTAssertEqual(check.value as? String, "0")
        XCTAssertEqual(copySelection(), "Checkout")
        let dragged = dragAndCopy(
            point(check, 0).withOffset(CGVector(dx: 34, dy: 0)),
            point(check, 0).withOffset(CGVector(dx: 145, dy: 0)),
            name: "Issue193-check"
        )
        XCTAssertTrue(dragged.contains("regression"), dragged)
        waitForSingleClick()
        XCTAssertEqual(check.value as? String, "0")
        word.click()
        waitForSingleClick()
        XCTAssertEqual(check.value as? String, "0")
        word.click()
        expectValue("1", of: check)
    }

    func testIssue193DiffAcrossCodeRows() {
        openDiff()
        let first = text("setRetrying(true)")
        let last = text("setRetrying(false)")
        let copied = dragAndCopy(
            codePoint(first, columns: 1.6),
            codePoint(last, columns: 10.5),
            name: "Issue193-diff"
        )
        continueAfterFailure = true
        XCTAssertTrue(copied.contains("await retryPayment(order.id);"), copied)
        XCTAssertTrue(copied.contains("setRetrying(false);"), copied)
        XCTAssertTrue(copied.contains("\n"), copied)
        let composer = app.descendants(matching: .any)["inline-composer-field"].firstMatch
        XCTAssertFalse(composer.waitForExistence(timeout: NSEvent.doubleClickInterval + 0.5))

        let word = codePoint(first, columns: 3.8)
        word.doubleClick()
        XCTAssertEqual(copySelection(), "setRetrying")
        XCUIElement.perform(withKeyModifiers: .shift) {
            codePoint(last, columns: 10.5).click()
        }
        let extended = copySelection()
        XCTAssertTrue(extended.hasPrefix("setRetrying(true);"), extended)
        XCTAssertTrue(extended.contains("await retryPayment(order.id);"), extended)
        app.typeKey("a", modifierFlags: .command)
        let wholeDiff = copySelection()
        XCTAssertTrue(wholeDiff.contains("import { useState }"), String(wholeDiff.prefix(200)))
        XCTAssertTrue(wholeDiff.contains("export async function retryPayment(orderId)"))
        XCTAssertFalse(wholeDiff.contains("Add to review"))
        XCTAssertFalse(wholeDiff.contains("@@"))
        XCUIElement.perform(withKeyModifiers: .shift) {
            codePoint(last, columns: 10.5).click()
        }
        let shortened = copySelection()
        XCTAssertTrue(shortened.contains("import { useState }"))
        XCTAssertFalse(shortened.contains("export async function retryPayment(orderId)"))
        word.click()
        XCTAssertFalse(composer.waitForExistence(timeout: NSEvent.doubleClickInterval + 0.5))
        XCTAssertEqual(copySelection(), "")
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
        let copied = dragAndCopy(
            point(field, 0.005, 0.17),
            point(field, 0.2, 0.83),
            name: "Issue193-composer"
        )
        XCTAssertTrue(copied.contains("second line\nthird"), copied)
        XCTAssertTrue(copied.contains("line\nsecond"), copied)
        app.typeKey("a", modifierFlags: .command)
        XCTAssertEqual(copySelection(), fixture)
    }

    func testIssue193AskRightClickKeepsTheMessageMenu() {
        openPR()
        app.buttons["pr-ask"].click()
        let answer = text("reuses the original cart")
        XCTAssertTrue(answer.wait(for: \.isHittable, toEqual: true, timeout: 5))
        let stop = app.menuItems["Stop Selecting"].firstMatch
        // Edit also has a Copy item. Only the answer's popup contains Stop Selecting.
        let menu = app.menus.containing(.menuItem, identifier: "Stop Selecting").firstMatch
        let copy = menu.menuItems["Copy"].firstMatch
        point(answer, 0.2, 0.45).rightClick()
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
        point(answer, 0.2, 0.45).doubleClick()
        point(answer, 0.2, 0.45).rightClick()
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        NSPasteboard.general.clearContents()
        copy.click()
        let message = NSPasteboard.general.string(forType: .string) ?? ""
        XCTAssertTrue(message.hasPrefix("Yes. CheckoutView disables"), message)
        XCTAssertTrue(message.contains("**How duplicate charges are blocked**"), message)
        XCTAssertTrue(message.hasSuffix("instead of creating a new charge."), message)
        point(answer, 0.2, 0.45).rightClick()
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        stop.click()
        point(answer, 0.2, 0.45).rightClick()
        XCTAssertTrue(app.menuItems["Select Text"].waitForExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
    }

    func testIssue193AskAnswerAcrossWrappedLines() {
        openPR()
        app.buttons["pr-ask"].click()
        continueAfterFailure = true
        let answer = text("reuses the original cart")
        let copied = dragAndCopy(
            answer.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.2)),
            answer.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.95)),
            name: "Issue193-answer"
        )
        XCTAssertTrue(copied.contains("original cart"), copied)
        XCTAssertTrue(copied.contains("cached outcome"), copied)
        let blocks = acrossBlocks("CheckoutView disables", "reuses the original cart", name: "Issue193-ask-blocks")
        XCTAssertTrue(blocks.contains("How duplicate charges are blocked"), blocks)
        XCTAssertTrue(blocks.contains("CheckoutError.tsx"), blocks)
        XCTAssertTrue(blocks.contains("original cart"), blocks)
    }

    func testIssue193CommentAcrossMarkdownBlocksInDiff() {
        openPR(withComment: true)
        app.buttons["pr-files-changed"].click()
        let copied = acrossBlocks("Please check the limit", "Keep the cart", name: "Issue193-comment")
        XCTAssertTrue(copied.contains("check the limit"), copied)
        XCTAssertTrue(copied.contains("stop eventually"), copied)
        XCTAssertTrue(copied.contains("Keep the cart"), copied)
    }

    func testIssue193SingleClickThenShiftClick() {
        openDiff()
        let first = text("setRetrying(true)")
        let last = text("setRetrying(false)")
        codePoint(first, columns: 1.6).click()
        waitForSingleClick()
        XCUIElement.perform(withKeyModifiers: .shift) {
            codePoint(last, columns: 10.5).click()
        }
        let copied = copySelection()
        XCTAssertTrue(copied.contains("await retryPayment(order.id);"), copied)
        XCTAssertTrue(copied.contains("setRetrying(false);"), copied)
    }

    func testIssue193RiskAcrossWrappedLines() {
        // Opening a specific key line scrolls the navigator past the risk summary.
        openPR()
        app.buttons["pr-review-changes"].click()
        let risk = text("A retry can pay twice")
        XCTAssertTrue(risk.wait(for: \.isHittable, toEqual: true, timeout: 5))
        let copied = dragAndCopy(
            risk.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.25)),
            risk.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.75)),
            name: "Issue193-risk"
        )
        XCTAssertTrue(copied.contains("pay twice"), copied)
        XCTAssertTrue(copied.contains("ignore repeats"), copied)
    }

    func testIssue193DescriptionFromMiddleOfBlockTwoToMiddleOfBlockFour() {
        openPR()
        revealDescription()
        let first = text("begin begin")
        let last = text("finish finish")
        XCTAssertTrue(first.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(last.wait(for: \.isHittable, toEqual: true, timeout: 5))
        let copied = dragAndCopy(point(first, 0.53), point(last, 0.47), name: "Issue193-description-partial")
        XCTAssertEqual(copied, "begin\n\nA paragraph with bold, code and 🧭.\n\nfinish")
    }

    func testIssue193DescriptionAcrossWrappedLines() {
        openPR()
        let title = app.staticTexts["Show a retry button when checkout fails"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        let selectedTitle = dragAndCopy(point(title, 0.01), point(title, 0.95), name: "Issue193-title")
        continueAfterFailure = true
        XCTAssertTrue(selectedTitle.contains("retry button"), selectedTitle)
        revealDescription()
        // The heading is exposed as a header on Mac. It starts over the body, beside the edit button.
        let body = text("When a payment fails")
        let edit = app.buttons["pr-edit-description"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        let headingOffset = CGVector(dx: 0, dy: edit.frame.midY - body.frame.midY)
        let selectedHeading = dragAndCopy(
            point(body, 0.005).withOffset(headingOffset),
            point(body, 0.35).withOffset(headingOffset),
            name: "Issue193-heading"
        )
        XCTAssertTrue(selectedHeading.contains("Checkout"), selectedHeading)
        let blocks = acrossBlocks("When a payment fails", "The retry calls", name: "Issue193-description")
        XCTAssertTrue(blocks.contains("checkout now"), blocks)
        XCTAssertTrue(blocks.contains("retryPayment"), blocks)
        XCTAssertTrue(blocks.contains("\n"), blocks)
    }
}
