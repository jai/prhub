import XCTest

/// Switchable right-/left-handed ergonomics and unfolded split-pane PR review across compact (iPhone) and regular
/// (iPad / unfolded iPhone Duo) widths over generic sample PRs.
@MainActor
final class PRKitHandednessUITests: PRHubUITestCase {
    private let checkout = "Show a retry button when checkout fails"
    private let checkoutRef = "acme/web#412"

    override func setUpUI() {
        XCUIDevice.shared.appearance = .light
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDownUI() {
        XCUIDevice.shared.orientation = .portrait
    }

    func testHandednessSwitchDiffControlsNextPRAndBarAbsenceOnStandardLayouts() {
        launch()
        let toggle = app.buttons["pr-handedness-toggle"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 15), "toolbar handedness toggle exists")
        XCTAssertEqual(toggle.label, "Switch to Left-handed")

        openCheckout()
        assertThumbTriageBarAbsentAndActionsReachable()
        recordScreenshot("handedness-pr-right")

        // Switch to Left-handed via Settings and verify persistence back on the PRs tab.
        app.go(to: .settings)
        let leftSegment = app.buttons["Left-handed"].firstMatch
        XCTAssertTrue(app.scrollSettings(to: leftSegment), "Settings shows Handedness picker")
        leftSegment.tap()
        app.go(to: .prs)

        let reviewChanges = app.buttons["pr-review-changes"].firstMatch
        XCTAssertTrue(reviewChanges.waitForExistence(timeout: 5), "selected PR stays open after Settings switch")
        assertThumbTriageBarAbsentAndActionsReachable()
        recordScreenshot("handedness-pr-left")

        // A review box left open on the PR is still open after the diff: on iPad the diff's close builds the page again.
        app.buttons["pr-review-comment"].firstMatch.tap()
        let commentBox = app.descendants(matching: .any)["inline-composer-field"].firstMatch
        XCTAssertTrue(commentBox.waitForExistence(timeout: 5), "Comment opens its box")

        // Open the diff in Left-handed mode and verify the floating panel button sits on the leading (left) half.
        reviewChanges.tap()
        let panelButton = app.buttons["diff-files"].firstMatch
        XCTAssertTrue(panelButton.waitForExistence(timeout: 5), "diff floating panel button exists")
        if !app.isWide, app.buttons["key-lines-context-100"].waitForExistence(timeout: 3) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
            _ = waitFor { !self.app.buttons["key-lines-context-100"].exists }
        }
        let windowMidX = app.windows.firstMatch.frame.midX
        XCTAssertLessThan(
            panelButton.frame.midX,
            windowMidX,
            "left-handed aligns diff floating panel button to the leading (left) side"
        )
        recordScreenshot("handedness-diff-left")

        // Return to the PR and advance cleanly via the Next PR toolbar button. On iPad this is the left-handed
        // permanent split, whose bar once kept its title and buttons only until the queue came back (jai/prhub#79).
        app.back()
        XCTAssertFalse(app.otherElements["pr-thumb-triage-bar"].exists, "thumb triage bar stays absent after pop")
        let nextButton = app.buttons["pr-next"].firstMatch
        XCTAssertTrue(nextButton.waitForExistence(timeout: 5), "back on PR page with toolbar Next PR ready")
        XCTAssertTrue(commentBox.waitForExistence(timeout: 5), "the review box stays open after the diff")
        if app.isWide {
            XCTAssertFalse(app.buttons["TopOverflowBarButtonItem"].exists, "toolbar buttons stay out of the overflow menu")
            XCTAssertTrue(app.buttons["pr-ask"].firstMatch.exists, "toolbar Ask AI stays in the bar")
        }
        assertToolbarNextPRAdvancesQueue(nextButton)
    }

    func testUnfoldedSplitPaneMirrorsQueueAndDetailWhilePreservingSelection() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        launch()
        try XCTSkipUnless(app.isWide, "regular-width split pane only")

        let row = app.staticTexts[checkout]
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.tap()
        XCTAssertTrue(app.buttons["pr-review-changes"].waitForExistence(timeout: 5))
        assertThumbTriageBarAbsentAndActionsReachable()

        let window = app.windows.firstMatch.frame
        let listRow = app.buttons["pr-row-review-\(checkoutRef)"].firstMatch
        XCTAssertTrue(listRow.waitForExistence(timeout: 5))
        XCTAssertLessThan(listRow.frame.maxX, window.midX, "right-handed split view keeps queue on the leading half")
        recordScreenshot("split-pane-right")

        // Flip handedness directly from the PR Queue toolbar toggle and confirm panes swap without losing selection.
        let toggle = app.buttons["pr-handedness-toggle"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.tap()
        XCTAssertTrue(
            waitFor { listRow.exists && listRow.frame.minX >= window.midX - 2 },
            "left-handed split view moves queue to the trailing half"
        )
        let reviewChanges = app.buttons["pr-review-changes"].firstMatch
        XCTAssertTrue(reviewChanges.exists, "selected PR stays open after pane swap")
        XCTAssertLessThan(
            reviewChanges.frame.midX,
            window.midX + 80,
            "left-handed split view places active PR detail on the leading side"
        )
        assertThumbTriageBarAbsentAndActionsReachable()
        recordScreenshot("split-pane-left")
        assertToolbarNextPRAdvancesQueue(app.buttons["pr-next"].firstMatch)
    }

    func testUnfoldedPortraitFocusesPRWithOverlayQueueAndLandscapeExpandsSplit() throws {
        launch()
        let portraitWindow = app.windows.firstMatch.frame
        try XCTSkipUnless(
            app.isWide && portraitWindow.width < 900 && portraitWindow.height > portraitWindow.width,
            "medium regular unfolded portrait geometry only (e.g. iPhone Duo unfolded portrait or 11-inch iPad portrait)"
        )

        let row = app.staticTexts[checkout]
        XCTAssertTrue(row.waitForExistence(timeout: 15), "full-width PR Queue in unfolded portrait")
        row.tap()

        let reviewButton = app.buttons["pr-review-changes"].firstMatch
        XCTAssertTrue(reviewButton.waitForExistence(timeout: 5), "focused single-pane PR detail opens")
        assertThumbTriageBarAbsentAndActionsReachable()
        let queueToggle = app.buttons["pr-split-queue-toggle"].firstMatch
        XCTAssertTrue(queueToggle.waitForExistence(timeout: 5), "collapsible overlay Queue toggle appears in unfolded portrait")
        recordScreenshot("unfolded-portrait-focused-pr")

        // Open the overlay Queue drawer, verify the active PR row is listed, then dismiss.
        queueToggle.tap()
        let listRow = app.buttons["pr-row-review-\(checkoutRef)"].firstMatch
        XCTAssertTrue(listRow.waitForExistence(timeout: 5), "overlay PR Queue displays rows")
        recordScreenshot("unfolded-portrait-queue-overlay")
        queueToggle.tap()
        _ = waitFor { !listRow.exists }

        // Rotate to Unfolded Landscape: permanent side-by-side split auto-expands without losing the open PR.
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(
            waitFor {
                let frame = self.app.windows.firstMatch.frame
                return frame.width > frame.height && listRow.exists && reviewButton.exists
            },
            "rotating to unfolded landscape expands side-by-side Queue + PR Detail while preserving selected PR"
        )
        assertThumbTriageBarAbsentAndActionsReachable()
        recordScreenshot("unfolded-landscape-split")
    }

    private func assertThumbTriageBarAbsentAndActionsReachable() {
        XCTAssertFalse(app.otherElements["pr-thumb-triage-bar"].exists, "thumb triage bar stays absent off outer display")
        XCTAssertFalse(app.buttons["pr-triage-review-changes"].exists, "triage Review button absent off outer display")
        XCTAssertFalse(app.buttons["pr-triage-approve"].exists, "triage Approve button absent off outer display")
        XCTAssertFalse(app.buttons["pr-triage-ask"].exists, "triage Ask AI button absent off outer display")
        XCTAssertFalse(app.buttons["pr-triage-next-pr"].exists, "triage Next PR button absent off outer display")

        XCTAssertTrue(app.buttons["pr-review-changes"].firstMatch.waitForExistence(timeout: 5), "in-page Review changes reachable")
        XCTAssertTrue(app.buttons["pr-review-approve"].firstMatch.waitForExistence(timeout: 5), "in-page Approve reachable")
        XCTAssertTrue(app.buttons["pr-ask"].firstMatch.waitForExistence(timeout: 5), "toolbar Ask AI reachable")
        XCTAssertTrue(app.buttons["pr-next"].firstMatch.waitForExistence(timeout: 5), "toolbar Next PR reachable")
    }

    private func assertToolbarNextPRAdvancesQueue(_ nextButton: XCUIElement) {
        let reference = app.staticTexts["pr-reference"].firstMatch
        XCTAssertTrue(reference.waitForExistence(timeout: 5), "current PR reference visible before Next PR")
        let previousRef = reference.label
        XCTAssertTrue(waitFor { nextButton.exists && nextButton.isHittable }, "toolbar Next PR hittable")
        nextButton.tap()
        XCTAssertTrue(
            waitFor {
                let current = self.app.staticTexts["pr-reference"].firstMatch
                return current.exists && current.label != previousRef
            },
            "toolbar Next PR advances to the next pull request in the queue"
        )
    }

    private func launch(_ arguments: [String] = []) {
        app.terminate()
        app.launchArguments = ["-PRHubPaired", "-KeyRepeatEnabled", "<false/>"] + arguments
        app.launch()
    }

    private func openCheckout() {
        let row = app.staticTexts[checkout]
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.tap()
        XCTAssertTrue(app.buttons["pr-review-changes"].waitForExistence(timeout: 5))
    }
}
