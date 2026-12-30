import XCTest

/// A PR's page over the sample PRs, where only a screen shows it: the review box above the keyboard, and Open in GitHub's
/// menu. What the page decides is `PRScreenModelTests`'; Ask's width is `PresentedWidthTests`'. Pictures stay in the
/// test's result bundle.
@MainActor
final class PRKitPRPageUITests: PRHubUITestCase {
    private let checkout = "Show a retry button when checkout fails"
    private let rateLimit = "Rate-limit the password reset endpoint"

    override func setUpUI() {
        XCUIDevice.shared.appearance = .light
        XCUIDevice.shared.orientation = .portrait
    }

    func testRequestedChangesRunFromReviewToVerdictToPoints() {
        launch()
        openPR("fix: Keep the cart when the app is closed")
        let card = app.descendants(matching: .any)["pr-change-request-card"].firstMatch
        let heading = card.descendants(matching: .any)["pr-change-request-heading"].firstMatch
        XCTAssertTrue(app.reveal(heading))
        let labels = [
            "You requested changes", "Review requested again", "Partly fixed",
            "Added a launch-restore test", "Your requested points", "Add a test for a cart restored at launch",
        ]
        let rows = labels.map { text in
            card.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        }
        for row in rows {
            XCTAssertTrue(row.waitForExistence(timeout: 3))
        }
        XCTAssertTrue(card.staticTexts["1 of 2 fixed"].exists)
        XCTAssertTrue(card.buttons["pr-change-request-recheck"].exists)
        for (above, below) in zip(rows, rows.dropFirst()) {
            XCTAssertLessThan(above.frame.midY, below.frame.midY)
        }
    }

    /// The bug bash's keyboard bug (2026-11-10): six lines in the review's box with the keyboard up, and the button
    /// that sends it still shows above the keys. This check requires the software keyboard.
    func testAReviewsSendButtonStaysAboveTheKeyboard() throws {
        launch([])
        openCheckout()
        let request = app.buttons["pr-review-request-changes"]
        for _ in 0 ..< 5 {
            guard !app.holdsOnceStill(request, { request.exists && request.isHittable }) else { break }
            app.swipeUp(velocity: .slow)
        }
        request.tap()
        let field = app.descendants(matching: .any)["inline-composer-field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("line one\nline two\nline three\nline four\nline five\nline six")
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), "the software keyboard must be visible for this layout check")
        let send = app.buttons["inline-composer-send"]
        XCTAssertTrue(waitFor { send.exists && send.isHittable && send.frame.maxY <= keyboard.frame.minY },
                      "the send button remains above the software keyboard")
        try picture("review-box-keyboard-up")
        XCTAssertLessThanOrEqual(send.frame.maxY, keyboard.frame.minY, "the send button overlaps the keyboard")
    }

    /// jai/prhub#185: words typed after Approve stay in the box when Request changes or Comment is tapped instead. The
    /// three buttons share one draft for the PR; only the answer changes.
    func testIssue185ReviewWordsStayWhenTheReviewTypeChanges() throws {
        launch([])
        openCheckout()
        let approve = app.buttons["pr-review-approve"]
        for _ in 0 ..< 5 {
            guard !app.holdsOnceStill(approve, { approve.exists && approve.isHittable }) else { break }
            app.swipeUp(velocity: .slow)
        }
        approve.tap()
        let field = app.descendants(matching: .any)["inline-composer-field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        let words = "Looks good, one nit"
        field.typeText(words)
        XCTAssertTrue(waitFor { (field.value as? String) == words }, "the words are in the Approve box")

        for (button, name) in [("pr-review-request-changes", "Request changes"), ("pr-review-comment", "Comment")] {
            app.buttons[button].tap()
            let box = app.descendants(matching: .any)["inline-composer-field"].firstMatch
            XCTAssertTrue(box.waitForExistence(timeout: 5), "the \(name) box is open")
            XCTAssertTrue(waitFor { (box.value as? String) == words }, "the words stay after switching to \(name)")
        }
        app.buttons["pr-review-approve"].tap()
        XCTAssertTrue(waitFor { (field.value as? String) == words }, "the words stay after switching back to Approve")
        try picture("issue-185-review-words-kept")
    }

    /// The way into the diff and the review buttons come before the PR at a glance and the description, all on screen
    /// as the page opens (Jai's feedback, 2026-11-23: they sat under the summary, below the fold).
    func testTheReviewButtonsAreAboveTheFoldAndBeforeTheDescription() throws {
        launch()
        openCheckout()
        let buttons = [
            "pr-files-changed", "pr-review-changes", "pr-review-approve", "pr-review-request-changes", "pr-review-comment",
        ].map { app.buttons[$0] }
        app.waitForStill(buttons[0])
        try picture("pr-page-top")
        for button in buttons {
            XCTAssertTrue(app.isClearOfBars(button), "\(button) is on screen without scrolling")
        }
        XCTAssertLessThanOrEqual(buttons[0].frame.maxY, buttons[2].frame.minY, "Files changed, then the review buttons")
        let actionsEnd = try XCTUnwrap(buttons.map(\.frame.maxY).max())
        let summary = app.descendants(matching: .any)["pr-summary"].firstMatch
        XCTAssertTrue(summary.exists)
        XCTAssertLessThanOrEqual(actionsEnd, summary.frame.minY, "the PR at a glance is under them")

        // The page is lazy: the description is made as it comes near, so it is measured against what is still drawn.
        let checks = app.buttons["checks-header"]
        XCTAssertTrue(app.reveal(checks))
        for button in buttons where button.exists {
            XCTAssertLessThan(button.frame.maxY, checks.frame.minY, "the status is under them")
        }
        let description = app.buttons["pr-edit-description"]
        for _ in 0 ..< 5 {
            guard !description.exists else { break }
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(description.exists)
        for button in buttons where button.exists {
            XCTAssertLessThan(button.frame.maxY, description.frame.minY, "the description is under them")
        }
        if checks.exists {
            XCTAssertLessThan(checks.frame.maxY, description.frame.minY, "the status is still over the description")
        }
        try picture("pr-page-description")
    }

    /// A long press on Open in GitHub offers the PR's link, to copy or to share.
    func testALongPressOnOpenInGitHubOffersThePRsLink() throws {
        launch(["-PRHubTraceAnimations"])
        openCheckout()
        let open = app.descendants(matching: .any)["open-in-github"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        try traceIssue208("link menu") {
            open.press(forDuration: 1.2)
            XCTAssertTrue(app.buttons["pr-link-copy"].waitForExistence(timeout: 5))
            try picture("open-in-github-menu")
            app.buttons["pr-link-copy"].tap()
        }
        XCTAssertTrue(app.buttons["pr-review-changes"].waitForExistence(timeout: 5), "still on the PR, not in a browser")
    }

    /// The checks list starts collapsed even when checks are failing, and expands/collapses when its header is tapped.
    func testChecksListStartsCollapsedWhenFailingAndExpandsOnTap() throws {
        launch()
        openPR(rateLimit)
        let checks = app.buttons["checks-header"]
        XCTAssertTrue(app.reveal(checks), "the checks summary row is reachable")
        XCTAssertEqual(checks.value as? String, "collapsed", "the checks list starts collapsed even when failing")
        let group = app.buttons["check-group-visual proof"]
        XCTAssertFalse(group.exists, "individual check rows are hidden while collapsed")
        try picture("pr-page-checks-collapsed")

        checks.tap()
        XCTAssertEqual(checks.value as? String, "open", "tapping the checks header expands the list")
        XCTAssertTrue(app.reveal(group), "check rows appear after expanding the checks list")
        try picture("pr-page-checks-expanded")

        XCTAssertTrue(app.reveal(checks))
        checks.tap()
        XCTAssertEqual(checks.value as? String, "collapsed", "tapping the checks header again collapses the list")
        XCTAssertTrue(waitFor { !group.exists }, "check rows hide again when collapsed")
    }

    func testBlockedRowExpandsToShowMergeReasons() throws {
        launch(["-PRHubBlockedStatus"])
        openPR("fix: Keep the cart when the app is closed")
        let blocked = app.buttons["merge-block-header"]
        XCTAssertTrue(app.reveal(blocked))
        XCTAssertTrue(blocked.label.contains("Blocked"))
        XCTAssertEqual(blocked.value as? String, "collapsed")
        let reason = app.staticTexts["Changes requested by octocat."]
        let check = app.staticTexts["Required check integration hasn't reported yet."]
        XCTAssertFalse(reason.exists)
        XCTAssertFalse(check.exists)

        blocked.tap()
        XCTAssertEqual(blocked.value as? String, "open")
        XCTAssertTrue(app.reveal(reason))
        XCTAssertTrue(app.reveal(check))
        try picture("pr-page-blocked-expanded")

        XCTAssertTrue(app.reveal(blocked))
        blocked.tap()
        XCTAssertEqual(blocked.value as? String, "collapsed")
        XCTAssertTrue(waitFor { !reason.exists && !check.exists })
    }

    func testAIReviewShowsGenerationForAllSections() {
        launch(["-PRHubReviewGeneration", "pending", "-prhubAlertsDeclined", "YES"])
        openCheckout()

        let indicator = app.descendants(matching: .any)["pr-review-generating"].firstMatch
        XCTAssertTrue(indicator.waitForExistence(timeout: 5), "the AI review card appears while work is pending")
        assertAIReviewStatuses("Generating…")
        XCTAssertTrue(app.buttons["pr-files-changed"].isHittable, "generation leaves the diff accessible")
    }

    func testAIReviewShowsFailureForAllSections() {
        launch(["-PRHubReviewGeneration", "failed", "-prhubAlertsDeclined", "YES"])
        openCheckout()

        assertAIReviewStatuses("Generation failed")
        XCTAssertFalse(app.descendants(matching: .any)["pr-review-generating"].firstMatch.exists)
    }

    func testAIReviewSetupLinkOpensTheKeyFieldInSettings() {
        app.launch(["-PRHubHosted", "-prhubAlertsDeclined", "YES"], appearance: .light)
        openCheckout()

        let setup = app.descendants(matching: .any)["pr-review-ai-settings"].firstMatch
        XCTAssertTrue(app.reveal(setup))
        setup.tap()

        let field = app.secureTextFields["prhub-anthropic-key-field"]
        XCTAssertTrue(waitFor { field.exists && app.isClearOfBars(field) }, "the link brings the AI key field into view")
        XCTAssertTrue(app.buttons["prhub-anthropic-key-save"].exists)
    }

    // MARK: - Helpers

    private func assertAIReviewStatuses(_ expectedValue: String) {
        let sections = [("scope", "Scope check"), ("summary", "Summary"), ("key-lines", "Key lines")]
        for (id, name) in sections {
            let status = app.descendants(matching: .any)["pr-review-\(id)-status"].firstMatch
            XCTAssertTrue(status.waitForExistence(timeout: 5), "the \(name) status is exposed")
            XCTAssertTrue(status.label.contains(name), "the status names its section")
            // SwiftUI can fold a combined element's accessibility value into its label.
            let value = status.value as? String
            XCTAssertTrue(value == expectedValue || status.label.contains(expectedValue), "\(name) is \(expectedValue)")
        }
    }

    private func launch(_ arguments: [String] = []) {
        app.terminate()
        app.launchArguments = ["-PRHubPaired"] + arguments
        app.launch()
    }

    private func openCheckout() {
        openPR(checkout)
    }

    private func openPR(_ title: String) {
        app.openPR(title)
        XCTAssertTrue(app.buttons["pr-review-changes"].waitForExistence(timeout: 5))
    }

    private func picture(_ name: String) throws {
        recordScreenshot("\(name)-light")
    }
}
