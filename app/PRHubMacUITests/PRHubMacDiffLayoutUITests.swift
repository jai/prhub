import XCTest

/// The Mac diff layout over the sample PR acme/web#412: the Files | Key lines panel sits side-by-side beside the diff
/// without overlapping the diff, the key lines stepper, or the bottom review bar; the diff remains scrollable while the
/// panel is open; and both the panel close button and the toolbar toggle button close and reopen the panel cleanly.
@MainActor
final class PRHubMacDiffLayoutUITests: PRHubMacUITestCase {
    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    /// The app's window alone, never the whole screen.
    private func picture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Not `async`: with `continueAfterFailure` off, a failed assertion in an async test never returned.
    func testMacDiffPanelIsSideBySideNonBlockingAndTogglesCleanly() {
        // No windows of an earlier run. First, so it is read as a pair.
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-PRHubPaired"]
        app.launch()
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Show a retry button when checkout fails"))
            .firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 30), "the sample PR's card")
        app.activate()
        card.click()

        let review = app.buttons["pr-review-changes"].firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 15), "the PR's page")
        XCTAssertTrue(card.isHittable, "the PR list stays visible when a PR is open")
        XCTAssertLessThanOrEqual(card.frame.maxX, review.frame.minX, "the list is beside the detail")
        picture("mac-pr-list-and-detail")
        review.click()

        let panel = element("diff-panel")
        let closeButton = element("diff-panel-close")
        let toolbarToggle = app.buttons["diff-files"].firstMatch
        let table = app.tables.firstMatch
        let stepperPosition = element("key-line-position")
        let approve = app.buttons["pr-review-approve"].firstMatch
        let requestChanges = app.buttons["pr-review-request-changes"].firstMatch
        let comment = app.buttons["pr-review-comment"].firstMatch

        XCTAssertTrue(panel.waitForExistence(timeout: 15), "the Files | Key lines panel opens beside the diff")
        XCTAssertTrue(closeButton.waitForExistence(timeout: 5), "the close button in the panel header")
        XCTAssertTrue(toolbarToggle.waitForExistence(timeout: 5), "the sidebar toggle in the toolbar")
        XCTAssertEqual(toolbarToggle.value as? String, "open", "toolbar toggle reflects open panel state")
        XCTAssertTrue(table.waitForExistence(timeout: 10), "the diff table")
        XCTAssertTrue(stepperPosition.waitForExistence(timeout: 10), "the key lines stepper")
        XCTAssertTrue(approve.waitForExistence(timeout: 5), "Approve button")
        XCTAssertTrue(requestChanges.waitForExistence(timeout: 5), "Request changes button")
        XCTAssertTrue(comment.waitForExistence(timeout: 5), "Comment button")

        // Panel sits side-by-side to the right of the diff, stepper, and bottom review bar — zero overlap.
        let panelFrame = panel.frame
        let tableFrameWithPanel = table.frame
        XCTAssertLessThanOrEqual(
            tableFrameWithPanel.maxX, panelFrame.minX + 2,
            "diff table (\(tableFrameWithPanel)) ends before panel (\(panelFrame))"
        )
        XCTAssertLessThanOrEqual(
            stepperPosition.frame.maxX, panelFrame.minX + 2,
            "key lines stepper (\(stepperPosition.frame)) stays clear of panel (\(panelFrame))"
        )
        XCTAssertLessThanOrEqual(
            stepperPosition.frame.maxY, requestChanges.frame.minY + 2,
            "key lines stepper (\(stepperPosition.frame)) sits above review bar (\(requestChanges.frame))"
        )
        XCTAssertLessThanOrEqual(
            comment.frame.maxX, panelFrame.minX + 2,
            "Comment button (\(comment.frame)) stays clear of panel (\(panelFrame))"
        )
        XCTAssertTrue(comment.isHittable, "Comment button is hittable while panel is open")
        XCTAssertTrue(stepperPosition.isHittable, "key lines stepper is hittable while panel is open")
        picture("mac-diff-panel-open")

        // Clicking a key line jumps to that line and keeps the side-by-side sidebar open.
        let firstKeyLine = app.buttons["key-line-src/checkout/CheckoutError.tsx:RIGHT:9"].firstMatch
        XCTAssertTrue(firstKeyLine.waitForExistence(timeout: 5), "first key line in sidebar")
        firstKeyLine.click()
        XCTAssertTrue(element("key-line-note").waitForExistence(timeout: 5), "key line note appears in diff")
        XCTAssertTrue(panel.exists, "clicking a key line in column mode keeps the sidebar open")
        XCTAssertEqual(toolbarToggle.value as? String, "open", "toolbar toggle stays open after key line click")

        // Diff remains scrollable while the panel is open.
        let pendingEdit = app.buttons["pending-edit"].firstMatch
        XCTAssertTrue(pendingEdit.waitForExistence(timeout: 10), "pending comment card in diff")
        let beforeScrollY = pendingEdit.frame.minY
        table.scroll(byDeltaX: 0, deltaY: -160)
        for _ in 0 ..< 30 {
            guard pendingEdit.frame.minY >= beforeScrollY - 10 else { break }
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.1))
        }
        XCTAssertLessThan(
            pendingEdit.frame.minY, beforeScrollY - 10,
            "diff scrolled while panel remained open (before \(beforeScrollY), after \(pendingEdit.frame.minY))"
        )
        XCTAssertTrue(panel.exists, "scrolling the diff keeps the side-by-side panel open")

        // Close button in panel header closes the panel and gives the diff full width.
        closeButton.click()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5), "panel closes on close button click")
        XCTAssertEqual(toolbarToggle.value as? String, "closed", "toolbar toggle reflects closed panel state")
        XCTAssertGreaterThan(
            table.frame.width, tableFrameWithPanel.width + 150,
            "diff expands to full width when panel closes (with panel \(tableFrameWithPanel.width), without \(table.frame.width))"
        )
        picture("mac-diff-panel-closed")

        // Toolbar toggle reopens and closes the panel cleanly.
        toolbarToggle.click()
        XCTAssertTrue(panel.waitForExistence(timeout: 5), "toolbar toggle reopens panel")
        XCTAssertEqual(toolbarToggle.value as? String, "open")
        toolbarToggle.click()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5), "toolbar toggle closes panel again")
        XCTAssertEqual(toolbarToggle.value as? String, "closed")
    }

    func testMacAskSheetClosesByButtonOutsideClickAndEscape() {
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-PRHubPaired"]
        app.launch()
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Show a retry button when checkout fails"))
            .firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 30), "the sample PR's card")
        app.activate()
        card.click()

        let review = app.buttons["pr-review-changes"].firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 15), "the PR's page")
        review.click()

        let askButton = app.buttons["pr-ask"].firstMatch
        XCTAssertTrue(askButton.waitForExistence(timeout: 15), "Ask AI button in diff toolbar")

        // 1. Explicit Close (✕) button in the sheet header dismisses it.
        askButton.click()
        let closeButton = element("pr-ask-close")
        let sheet = element("pr-ask-sheet")
        XCTAssertTrue(closeButton.waitForExistence(timeout: 5), "Close button in Ask AI dialog header")
        XCTAssertTrue(sheet.waitForExistence(timeout: 5), "Ask AI dialog content")
        picture("mac-ask-sheet-open")
        closeButton.click()
        XCTAssertTrue(closeButton.waitForNonExistence(timeout: 5), "Close button dismisses Ask AI dialog")

        // 2. Clicking outside the dialog on the parent window dismisses it cleanly.
        askButton.click()
        XCTAssertTrue(closeButton.waitForExistence(timeout: 5), "Ask AI dialog reopened")
        let window = app.windows.firstMatch
        let sheetFrame = sheet.frame
        XCTAssertGreaterThan(sheetFrame.minX, window.frame.minX + 30, "room to click outside on the left backdrop")
        window.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: 20, dy: window.frame.height / 2))
            .click()
        XCTAssertTrue(closeButton.waitForNonExistence(timeout: 5), "clicking outside dismisses Ask AI dialog")

        // 3. Pressing Escape still dismisses it.
        askButton.click()
        XCTAssertTrue(closeButton.waitForExistence(timeout: 5), "Ask AI dialog reopened for Escape check")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(closeButton.waitForNonExistence(timeout: 5), "Escape dismisses Ask AI dialog")
    }

    func testMacAskSheetPopsOutIntoStandaloneWindowAndReopensCleanly() {
        // Key/value pairs first so macOS UserDefaults does not leave a bare token as a document path.
        app.launchArguments = [
            "-ApplePersistenceIgnoreState", "YES",
            "-PRHubAskState", "active",
            "-PRHubAppearance", "dark",
            "-PRHubPaired",
        ]
        app.launch()
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Show a retry button when checkout fails"))
            .firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 30), "the sample PR's card")
        app.activate()
        card.click()

        let askButton = app.buttons["pr-ask"].firstMatch
        XCTAssertTrue(askButton.waitForExistence(timeout: 15), "Ask AI button in PR toolbar")
        askButton.click()

        let popOutButton = element("pr-ask-pop-out")
        let sheet = element("pr-ask-sheet")
        let assistantMessage = element("chat-message-agent-ask-1")
        let replyText = app.staticTexts.matching(
            NSPredicate(format: "value CONTAINS[c] %@", "reuses the original cart")
        ).firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 5), "Ask AI modal sheet opens")
        XCTAssertTrue(popOutButton.waitForExistence(timeout: 5), "Pop out button appears in sheet header")
        XCTAssertTrue(assistantMessage.waitForExistence(timeout: 10), "assistant reply container renders inside sheet")
        XCTAssertTrue(replyText.waitForExistence(timeout: 5), "assistant reply text renders inside sheet")
        picture("mac-ask-sheet-over-pr")
        XCTAssertGreaterThanOrEqual(
            assistantMessage.frame.width / sheet.frame.width, 0.88,
            "assistant message (\(assistantMessage.frame.width) pt) fills sheet width (\(sheet.frame.width) pt)"
        )
        XCTAssertGreaterThanOrEqual(
            replyText.frame.width / sheet.frame.width, 0.76,
            "assistant text (\(replyText.frame.width) pt) fills sheet width (\(sheet.frame.width) pt); old 75% cap was ~64%"
        )
        popOutButton.click()

        let askWindow = element("pr-ask-window")
        XCTAssertTrue(askWindow.waitForExistence(timeout: 10), "standalone Ask AI window opens")
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5), "modal sheet dismisses cleanly on pop out")
        XCTAssertGreaterThanOrEqual(app.windows.count, 2, "PR window and popped-out Ask window coexist")
        let askWindowContainer = app.windows.containing(.any, identifier: "pr-ask-window").firstMatch
        let windowScope = askWindowContainer.exists ? askWindowContainer : askWindow
        let poppedMessage = windowScope.descendants(matching: .any)["chat-message-agent-ask-1"].firstMatch
        let poppedReply = windowScope.staticTexts.matching(
            NSPredicate(format: "value CONTAINS[c] %@", "reuses the original cart")
        ).firstMatch
        XCTAssertTrue(poppedMessage.waitForExistence(timeout: 10), "live Ask conversation appears in standalone window")
        XCTAssertTrue(poppedReply.waitForExistence(timeout: 5), "assistant reply text appears in standalone window")
        let heightBeforeScale = poppedMessage.frame.height
        let askPicture = XCTAttachment(screenshot: windowScope.screenshot())
        askPicture.name = "mac-ask-standalone-window"
        askPicture.lifetime = .keepAlways
        add(askPicture)
        XCTAssertGreaterThanOrEqual(
            poppedMessage.frame.width / askWindow.frame.width, 0.88,
            "assistant message (\(poppedMessage.frame.width) pt) fills standalone window width (\(askWindow.frame.width) pt)"
        )

        // View → Make Text Bigger scales the popped-out Ask window live without losing its registration.
        app.typeKey("=", modifierFlags: .command)
        app.typeKey("=", modifierFlags: .command)
        app.typeKey("=", modifierFlags: .command)
        for _ in 0 ..< 20 {
            guard poppedMessage.frame.height <= heightBeforeScale + 10 else { break }
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.1))
        }
        XCTAssertGreaterThan(
            poppedMessage.frame.height, heightBeforeScale + 10,
            "Make Text Bigger scales popped-out Ask text live (before \(heightBeforeScale), after \(poppedMessage.frame.height))"
        )
        let scaledPicture = XCTAttachment(screenshot: windowScope.screenshot())
        scaledPicture.name = "mac-ask-standalone-window-large"
        scaledPicture.lifetime = .keepAlways
        add(scaledPicture)
        app.typeKey("0", modifierFlags: .command)

        // Close the popped-out Ask window with Cmd+W and verify reopening Ask works cleanly.
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(askWindow.waitForNonExistence(timeout: 5), "Cmd+W closes popped-out Ask window")

        askButton.click()
        XCTAssertTrue(sheet.waitForExistence(timeout: 5), "Ask AI sheet reopens cleanly after closing standalone window")
    }
}
