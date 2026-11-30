import XCTest

/// The review not submitted yet, on the Mac, over the sample PR that comes with one begun on github.com (acme/web#412):
/// its page lists the comment with no line in the diff, and its diff, an AppKit table no Simulator shows, has the
/// comment on a line under that line, with Edit and Delete. A line's box adds to that one review. Pictures stay in the
/// test's result bundle.
@MainActor
final class PRHubMacPendingReviewUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        app.terminate()
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    private func words(_ text: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)).firstMatch
    }

    /// The app's window alone, never the whole screen.
    private func picture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Not `async`: with `continueAfterFailure` off, a failed assertion in an async test never returned.
    func testThePendingReviewShowsOnThePRsPageAndUnderItsLineInTheDiff() {
        // No windows of an earlier run. First, so it is read as a pair.
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-PRHubPaired"]
        app.launch()
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Show a retry button when checkout fails"))
            .firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 30), "the sample PR's card")
        app.activate()
        card.click()

        XCTAssertTrue(app.buttons["pr-review-changes"].firstMatch.waitForExistence(timeout: 15), "the PR's page")
        XCTAssertTrue(element("pr-pending-list").waitForExistence(timeout: 5), "the page's list of pending comments")
        XCTAssertTrue(words("This file could use a test for the retry.").exists, "the comment on a whole file")
        XCTAssertTrue(words("src/checkout/CheckoutError.tsx").exists, "with its file's path")
        let pendingBanner = app.buttons["pr-pending-comments"].firstMatch
        XCTAssertTrue(pendingBanner.waitForExistence(timeout: 5), "GitHub's count banner")
        XCTAssertEqual(pendingBanner.label, "2 pending comments will go with your review", "GitHub's count")
        picture("mac-pending-page")

        app.buttons["pr-files-changed"].firstMatch.click()
        XCTAssertTrue(words("Should a retry stop after a few tries?").waitForExistence(timeout: 15), "the comment on a line")
        XCTAssertTrue(app.buttons["pending-edit"].firstMatch.exists, "Edit")
        XCTAssertTrue(app.buttons["pending-delete"].firstMatch.exists, "Delete")

        // Clicking the pending comments banner opens the Pending Comments sheet and dismisses cleanly on macOS.
        let diffPendingBanner = app.buttons["pr-pending-comments"].firstMatch
        XCTAssertTrue(diffPendingBanner.waitForExistence(timeout: 5), "tappable pending comments banner on diff")
        diffPendingBanner.click()
        let pendingSheet = element("pr-pending-sheet")
        let pendingClose = element("pr-pending-sheet-close")
        XCTAssertTrue(pendingSheet.waitForExistence(timeout: 5), "Pending Comments sheet opens")
        XCTAssertTrue(pendingClose.waitForExistence(timeout: 5), "explicit close button in Pending Comments sheet")
        XCTAssertTrue(app.buttons["pr-pending-row-sample-pending-412-1"].firstMatch.exists, "line comment row")
        XCTAssertTrue(app.buttons["pr-pending-row-sample-pending-412-2"].firstMatch.exists, "file comment row")
        picture("mac-pending-sheet")
        pendingClose.click()
        XCTAssertTrue(pendingSheet.waitForNonExistence(timeout: 5), "close button dismisses Pending Comments sheet")

        // Clicking outside on the parent window backdrop dismisses the Pending Comments sheet cleanly.
        diffPendingBanner.click()
        XCTAssertTrue(pendingSheet.waitForExistence(timeout: 5), "Pending Comments sheet reopens for outside click")
        let window = app.windows.firstMatch
        let sheetFrame = pendingSheet.frame
        if sheetFrame.minX > window.frame.minX + 30 {
            window.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: 20, dy: window.frame.height / 2))
                .click()
            XCTAssertTrue(pendingSheet.waitForNonExistence(timeout: 5), "outside click dismisses Pending Comments sheet")
        } else {
            pendingClose.click()
            XCTAssertTrue(pendingSheet.waitForNonExistence(timeout: 5))
        }

        // Escape dismisses the Pending Comments sheet cleanly as well.
        diffPendingBanner.click()
        XCTAssertTrue(pendingSheet.waitForExistence(timeout: 5), "Pending Comments sheet reopens")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(pendingSheet.waitForNonExistence(timeout: 5), "Escape dismisses Pending Comments sheet")
        picture("mac-pending-diff")

        // A click on a line of code opens its box, in the table. The Mac's table draws its code itself and gives a
        // test no row to find, so the click goes by place: the line the pending comment sits under, just over its card.
        // The card is brought up from the window's foot first: with the diff's rows of hidden lines over it, it sat
        // half under the review bar, and a click measured from there landed on the card (CI's picture, 2026-11-26).
        // Two rows over the card's Edit is a line of code wherever the card's own top padding ends.
        let table = app.tables.firstMatch
        table.scroll(byDeltaX: 0, deltaY: -160)
        let edit = app.buttons["pending-edit"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 5), "the card, after the scroll")
        table.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: table.frame.width / 2, dy: edit.frame.minY - table.frame.minY - 60))
            .click()
        let send = app.buttons["inline-composer-send"].firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 5), "the line's box")
        XCTAssertTrue([send.label, send.title].contains("Add to review"), "label \(send.label), title \(send.title)")
        XCTAssertFalse(app.buttons["Start review"].exists, "there is always one review to add to")
        picture("mac-pending-add-box")
    }
}
