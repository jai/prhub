import XCTest

/// A PR's Ask AI chat status on the list, the PR page, and the diff page: a line on its row in the list while working
/// or answered unread, and on the PR's pages the toolbar's Ask AI highlighted plus the lower status bar above the tabs.
/// Also verifies that opening a PR with an existing Ask chat hydrates both the highlighted button and the lower status
/// bar without requiring the user to tap the chat button first.
@MainActor
final class PRHubAskStatusUITests: PRHubUITestCase {
    private let line = "pr-row-ask-acme/web#412"

    func testAWorkingChatShowsOnItsRowAndOnItsPRsPage() throws {
        app.launch(["-PRHubPaired", "-PRHubAskState", "working"], appearance: .light)
        let row = app.buttons[line]
        XCTAssertTrue(row.waitForExistence(timeout: 15), "the chat's line on its PR's row")
        XCTAssertFalse(app.buttons["pr-ask-status-bar"].exists, "no bar on the list")
        recordScreenshot("ask-status-list-working")

        try XCUIDevice.shared.system.open(handoff("https://github.com/acme/web/pull/412"))
        XCTAssertTrue(app.buttons["pr-review-changes"].waitForExistence(timeout: 10))
        let askButton = app.buttons["pr-ask"].firstMatch
        XCTAssertTrue(askButton.waitForExistence(timeout: 5), "the Ask AI button on the PR's page")
        XCTAssertTrue(
            waitFor(timeout: 5) { askButton.label == "Ask AI, Working" },
            "the Ask AI button highlights while working, got: \(askButton.label)"
        )
        let bar = app.buttons["pr-ask-status-bar"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "the bar on the PR's page")
        recordScreenshot("ask-status-pr-working")

        bar.tap()
        XCTAssertTrue(app.navigationBars["web#412"].waitForExistence(timeout: 5), "the bar opens the chat")
    }

    func testAnAnswerWaitingOpensFromItsRow() {
        app.launch(["-PRHubPaired", "-PRHubAskState", "answered"], appearance: .light)
        let row = app.buttons[line]
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        XCTAssertTrue(row.label.contains("Answer ready"))
        recordScreenshot("ask-status-list-answered")

        row.tap()
        XCTAssertTrue(app.navigationBars["web#412"].waitForExistence(timeout: 10), "the row's line opens the chat")
        recordScreenshot("ask-status-chat-opened")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.buttons["pr-review-changes"].waitForExistence(timeout: 5))
        let askButton = app.buttons["pr-ask"].firstMatch
        XCTAssertTrue(askButton.waitForExistence(timeout: 5))
        XCTAssertTrue(
            waitFor(timeout: 5) { askButton.label == "Ask AI, Active chat" },
            "once read, the Ask button stays highlighted as an active chat, got: \(askButton.label)"
        )
        let bar = app.buttons["pr-ask-status-bar"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "the lower status bar remains visible for an active chat")
        XCTAssertTrue(bar.label.contains("Active chat"), "bar reflects active chat after reading: \(bar.label)")
        recordScreenshot("ask-status-pr-read")
    }

    func testExistingAskChatHydratesOnPROpenWithHighlightedButtonAndStatusBar() {
        app.launch(["-PRHubPaired", "-PRHubAskState", "active"], appearance: .light)
        let prWithChat = app.staticTexts["Show a retry button when checkout fails"].firstMatch
        XCTAssertTrue(prWithChat.waitForExistence(timeout: 15), "sample PR row is visible")
        XCTAssertFalse(app.buttons["pr-ask-status-bar"].exists, "no bar on the list")
        XCTAssertFalse(app.buttons[line].exists, "an already-read active chat does not clutter the list row")

        // Open the PR directly without tapping the Ask AI button first.
        prWithChat.tap()
        XCTAssertTrue(app.buttons["pr-review-changes"].waitForExistence(timeout: 10), "PR page opened")

        let askButton = app.buttons["pr-ask"].firstMatch
        XCTAssertTrue(askButton.waitForExistence(timeout: 5), "Ask AI button on PR page")
        XCTAssertTrue(
            waitFor(timeout: 5) { askButton.label == "Ask AI, Active chat" },
            "Ask AI button is highlighted on open without tapping it first, got: \(askButton.label)"
        )
        let bar = app.buttons["pr-ask-status-bar"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "lower Ask status bar is visible on open")
        XCTAssertTrue(bar.label.contains("Active chat"), "lower bar shows active chat status: \(bar.label)")
        recordScreenshot("ask-status-pr-active")

        // Both indicators stay visible on the diff page without overlapping controls.
        app.buttons["pr-review-changes"].tap()
        XCTAssertTrue(app.buttons["diff-files"].waitForExistence(timeout: 10), "diff page opened")
        XCTAssertTrue(
            waitFor(timeout: 5) { app.buttons["pr-ask"].firstMatch.label == "Ask AI, Active chat" },
            "Ask AI button stays highlighted on the diff page"
        )
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "lower Ask status bar stays visible on the diff page")
        recordScreenshot("ask-status-diff-active")

        // Tapping the lower status bar opens the existing conversation; closing it preserves both indicators.
        bar.tap()
        XCTAssertTrue(app.navigationBars["web#412"].waitForExistence(timeout: 5), "status bar opens existing Ask chat")
        XCTAssertTrue(
            app.staticTexts.matching(
                NSPredicate(format: "label CONTAINS[c] %@", "disables the retry button")
            ).firstMatch.waitForExistence(timeout: 5),
            "existing answer is already loaded in the Ask sheet"
        )
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "lower Ask status bar remains after closing the sheet")

        // Navigating back to a PR without an Ask chat shows an unhighlighted button and no status bar.
        // Pop the diff back to the PR page; on compact widths also pop back to the PR list (on iPad's split view,
        // the PR list sidebar is already visible beside the PR detail once the diff closes).
        app.back()
        XCTAssertTrue(app.buttons["pr-review-changes"].waitForExistence(timeout: 5))
        if !app.isWide {
            app.back()
        }
        let prWithoutChat = app.staticTexts["Rate-limit the password reset endpoint"].firstMatch
        XCTAssertTrue(prWithoutChat.waitForExistence(timeout: 10), "second sample PR visible on list")
        XCTAssertTrue(waitFor(timeout: 5) { prWithoutChat.isHittable }, "second sample PR hittable on list")
        app.waitForStill(prWithoutChat)
        prWithoutChat.tap()
        XCTAssertTrue(app.navigationBars["acme/api#88"].waitForExistence(timeout: 10), "second PR opened")
        XCTAssertTrue(app.buttons["pr-review-changes"].waitForExistence(timeout: 10), "second PR detail loaded")
        let plainAskButton = app.buttons["pr-ask"].firstMatch
        XCTAssertTrue(plainAskButton.waitForExistence(timeout: 5))
        XCTAssertTrue(
            waitFor(timeout: 5) { plainAskButton.label == "Ask AI" },
            "PR without Ask chat keeps button unhighlighted, got: \(plainAskButton.label)"
        )
        XCTAssertTrue(
            waitFor(timeout: 5) { !app.buttons["pr-ask-status-bar"].exists },
            "PR without Ask chat shows no lower status bar"
        )
    }

    private func handoff(_ target: String) throws -> URL {
        var parts = URLComponents()
        parts.scheme = "prhub-pr"
        parts.host = "open"
        parts.queryItems = [URLQueryItem(name: "url", value: target)]
        return try XCTUnwrap(parts.url)
    }
}
