import notify
import XCTest

/// How a PR's diff is reached and left, over the sample PRs: Review changes pushes the diff over the PR with its panel
/// open on Key lines, so Back returns to the PR; a row's swipe and its menu land on the diff with the PR under it. On a
/// wide screen (an iPad) the list sits beside the PR and a diff takes the whole width, with its panel as a column; a
/// narrow Split View keeps the phone's layout. Where each way in lands is PRKit's `PRNavigationTests`. Pictures stay in the test's result bundle.
@MainActor
final class PRKitNavigationUITests: PRHubUITestCase {
    private let checkout = "Show a retry button when checkout fails"
    private let checkoutRef = "acme/web#412"

    override func setUpUI() {
        XCUIDevice.shared.appearance = .light
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDownUI() {
        XCUIDevice.shared.orientation = .portrait
    }

    func testReviewChangesPushesTheDiffWithKeyLinesOpenAndBackReturnsToThePR() throws {
        launch()
        openCheckout()
        app.buttons["pr-review-changes"].tap()
        assertOnDiffWithKeyLinesOpen()
        try picture("nav-review-changes-panel")

        // Clicking a key line in column mode keeps the sidebar open; in overlay mode it auto-closes the overlay.
        let firstKeyLine = app.buttons["key-line-src/checkout/CheckoutError.tsx:RIGHT:9"].firstMatch
        XCTAssertTrue(firstKeyLine.waitForExistence(timeout: 5), "first key line in diff order")
        firstKeyLine.tap()
        XCTAssertTrue(app.descendants(matching: .any)["key-line-note"].firstMatch.waitForExistence(timeout: 5), "jumped to key line")
        if isWide {
            XCTAssertTrue(app.buttons["key-lines-context-100"].exists, "column sidebar stays open after picking a key line")
            try picture("nav-wide-key-line-sidebar-open")
        } else {
            XCTAssertTrue(
                waitFor { !self.app.buttons["key-lines-context-100"].exists },
                "overlay panel auto-closes after picking a key line on compact width"
            )
        }

        // Tapping the pending comments banner opens the Pending Comments sheet with all pending comments.
        let pendingBanner = app.buttons["pr-pending-comments"].firstMatch
        XCTAssertTrue(pendingBanner.waitForExistence(timeout: 5), "tappable pending comments banner")
        pendingBanner.tap()
        let pendingSheet = app.descendants(matching: .any)["pr-pending-sheet"].firstMatch
        XCTAssertTrue(pendingSheet.waitForExistence(timeout: 5), "Pending Comments sheet opens")
        let lineRow = app.buttons["pr-pending-row-sample-pending-412-1"].firstMatch
        let fileRow = app.buttons["pr-pending-row-sample-pending-412-2"].firstMatch
        XCTAssertTrue(lineRow.waitForExistence(timeout: 5), "line pending comment is listed")
        XCTAssertTrue(fileRow.exists, "file pending comment is listed")
        try picture("nav-pending-comments-sheet")
        lineRow.tap()
        XCTAssertTrue(waitFor { !pendingSheet.exists }, "tapping a pending comment closes the sheet and jumps to the diff")
        if isWide {
            XCTAssertTrue(app.buttons["key-lines-context-100"].exists, "jumping to a pending comment keeps the column sidebar open")
        }

        backToThePRThenTheList()
    }

    /// The diff sends a review the way the PR's page does: the bar under the code, its box in the bar's place. Sent, it
    /// leaves the diff and its PR for the list, where the toast follows it under the nav bar (Jai's feedback, build 305).
    func testTheDiffHasTheReviewBarAndSendsAReview() throws {
        // A sample review lands in 0.9 s and its toast leaves 2 s later: on CI that was gone before the list's checks
        // reached it. With the fixture it lands in 10 s and its toast then stays: one look at the toast's words took
        // 2.5 s on a slow Mac and stepped over the whole 2 s that it said Approved (run 45788013207).
        launch(["-PRHubSlowReview"])
        openCheckout()
        app.buttons["pr-files-changed"].tap()
        XCTAssertTrue(app.buttons["diff-files"].waitForExistence(timeout: 5))
        for action in ["pr-review-approve", "pr-review-request-changes", "pr-review-comment"] {
            XCTAssertTrue(waitForHittable(app.buttons[action]), action)
        }
        XCTAssertEqual(app.buttons["pr-review-request-changes"].label, "Request changes")
        let widths = ["pr-review-approve", "pr-review-request-changes", "pr-review-comment"]
            .map { app.buttons[$0].frame.width }
        XCTAssertEqual(try XCTUnwrap(widths.max()) - XCTUnwrap(widths.min()), 0, accuracy: 1, "one bar of equal buttons")
        try picture("nav-diff-review-bar")
        let approve = app.buttons["pr-review-approve"]
        let approveLeft = approve.frame.minX
        approve.tap()
        let send = app.buttons["inline-composer-send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        XCTAssertEqual(send.frame.minX, approveLeft, accuracy: 1, "Approve stays on the left when its box opens")
        XCTAssertLessThan(send.frame.maxX, app.buttons["Cancel"].frame.minX)
        try picture("nav-diff-approve-open")
        XCTAssertFalse(app.buttons["pr-review-approve"].exists, "the box takes the bar's place")
        send.tap()
        XCTAssertTrue(waitFor { !app.buttons["diff-files"].exists }, "the review leaves the diff")
        XCTAssertTrue(app.staticTexts[checkout].waitForExistence(timeout: 5), "for the list")
        XCTAssertFalse(app.buttons["pr-review-changes"].exists, "not the PR")
        let toast = app.descendants(matching: .any)["pr-review-toast"]
        XCTAssertTrue(toast.waitForExistence(timeout: 5), "the toast follows the review on the list")
        let bar = app.navigationBars.firstMatch
        XCTAssertGreaterThanOrEqual(toast.frame.minY, bar.frame.maxY - 1, "under the nav bar, never over Back")
        let words = app.descendants(matching: .any)["pr-review-toast-words"]
        XCTAssertTrue(waitFor(timeout: 20) { words.label == "Approved" }, "and says it landed")
        try picture("nav-diff-review-sent-list")
    }

    func testIssue135TheGapDoesNotOpenRequestChangesAndTheComposerNamesItsAction() throws {
        launch()
        openCheckout()
        app.buttons["pr-files-changed"].tap()
        let requestChanges = app.buttons["pr-review-request-changes"].firstMatch
        let comment = app.buttons["pr-review-comment"].firstMatch
        XCTAssertTrue(waitForHittable(requestChanges))
        XCTAssertTrue(waitForHittable(comment))

        let heading = app.staticTexts["pr-request-changes-heading"]
        let send = app.buttons["inline-composer-send"]
        tapGap(between: requestChanges, and: comment)
        XCTAssertFalse(send.waitForExistence(timeout: 1), "the gap opens neither composer")

        requestChanges.tap()
        XCTAssertTrue(heading.waitForExistence(timeout: 5), "the composer identifies the action before sending")
        XCTAssertEqual(heading.label, "Request changes")
        XCTAssertTrue(send.exists)
        XCTAssertEqual(send.label, "Request changes")

        let field = app.descendants(matching: .any)["inline-composer-field"].firstMatch
        // XCTest can spend a full minute waiting for animations on either side of an action.
        // Measure the actions themselves so the test catches a stall even when the draft is correct.
        let typing = ProcessInfo.processInfo.systemUptime
        type("One suggestion.", into: field)
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - typing, 30, "The open review must settle before typing")
        let cancel = app.buttons["Cancel"]
        XCTAssertTrue(waitForHittable(cancel))
        XCTAssertTrue(waitFor { send.isHittable && send.isEnabled })
        let gap = ProcessInfo.processInfo.systemUptime
        tapGap(between: cancel, and: send)
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - gap, 30, "The composer must settle after a gap tap")
        XCTAssertTrue(heading.exists && send.isEnabled, "the gap neither cancels nor sends the review")
        XCTAssertEqual(field.value as? String, "One suggestion.")
        try picture("issue-135-request-changes-composer")
    }

    private func tapGap(between first: XCUIElement, and second: XCUIElement) {
        let frames = [first.frame, second.frame].sorted { $0.minX < $1.minX }
        let gapLeft = frames[0].maxX
        let gapRight = frames[1].minX
        let gapTop = max(frames[0].minY, frames[1].minY)
        let gapBottom = min(frames[0].maxY, frames[1].maxY)
        XCTAssertLessThan(gapLeft, gapRight, "button frames: \(frames)")
        XCTAssertLessThan(gapTop, gapBottom, "button frames: \(frames)")
        let offset = CGVector(
            dx: (gapLeft + gapRight) / 2 - app.frame.minX,
            dy: (gapTop + gapBottom) / 2 - app.frame.minY
        )
        XCTContext.runActivity(named: "Tap gap between \(first.identifier) and \(second.identifier), frames \(frames)") { _ in
            app.coordinate(withNormalizedOffset: .zero).withOffset(offset).tap()
        }
    }

    /// Submitting a review from the PR info page keeps the toast continuous when swiping back to the list and tapping
    /// back into the PR page.
    func testReviewToastFollowsNavigationBackToListAndIntoPR() {
        launchWithHeldReview()
        openCheckout()
        let approve = app.buttons["pr-review-approve"]
        XCTAssertTrue(waitForHittable(approve), "Approve button on PR page")
        approve.tap()
        let send = app.buttons["inline-composer-send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5), "composer send button")
        send.tap()

        let toast = app.descendants(matching: .any)["pr-review-toast"]
        let words = app.descendants(matching: .any)["pr-review-toast-words"]
        XCTAssertTrue(toast.waitForExistence(timeout: 5), "toast appears on PR page")
        XCTAssertEqual(words.label, "Submitting review…")

        if !isWide {
            // Interactive swipe-back from the left edge to the PR list, then tap back into the PR page.
            let leftEdge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5))
            let rightMid = app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
            leftEdge.press(forDuration: 0.05, thenDragTo: rightMid)
            XCTAssertTrue(waitForHittable(app.staticTexts[checkout]), "swiped back to PR list")
            XCTAssertTrue(toast.waitForExistence(timeout: 5), "toast stays visible on PR list")
            let listBar = app.navigationBars.firstMatch
            XCTAssertGreaterThanOrEqual(toast.frame.minY, listBar.frame.maxY - 1, "under list nav bar")

            openCheckout()
            XCTAssertTrue(toast.waitForExistence(timeout: 5), "toast stays visible when returning to PR page")
            let prBar = app.navigationBars.firstMatch
            XCTAssertGreaterThanOrEqual(toast.frame.minY, prBar.frame.maxY - 1, "under PR nav bar")
        }

        releaseReview()
        XCTAssertTrue(waitFor(timeout: 20) { words.label == "Approved" }, "review lands and toast says Approved")
    }

    func testIssue213ReturningToTheFirstPRShowsItsApprovalAfterASecondSubmission() {
        launchWithHeldReview(["-PRHubCountReviewSubmissions"])
        openCheckout()
        submitIssue162Approval()
        let submissions = app.descendants(matching: .any)["pr-fixture-review-submissions"].firstMatch
        XCTAssertTrue(waitFor { submissions.label == "1" })
        if !isWide {
            app.back()
        }
        app.openPR("Rate-limit the password reset endpoint")
        submitIssue162Approval()
        XCTAssertTrue(waitFor { submissions.label == "2" })
        XCTAssertEqual(app.descendants(matching: .any)["pr-review-toast-words"].label, "Submitting review…")
        releaseReview()
        let approve = app.buttons["pr-review-approve"].firstMatch
        XCTAssertTrue(waitFor(timeout: 20) { approve.label == "Approved" })
        if !isWide {
            app.back()
        }
        openCheckout()
        XCTAssertTrue(waitFor(timeout: 20) { approve.label == "Approved" })
    }

    func testIssue213DismissThenApproveOnlySubmitsOnce() {
        launchWithHeldReview(["-PRHubCountReviewSubmissions"])
        openCheckout()
        let approve = app.buttons["pr-review-approve"].firstMatch
        XCTAssertTrue(waitForHittable(approve))
        approve.tap()
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(waitForHittable(cancel))
        cancel.tap()
        XCTAssertTrue(waitFor { !app.buttons["inline-composer-send"].exists })
        submitIssue162Approval()
        let submissions = app.descendants(matching: .any)["pr-fixture-review-submissions"].firstMatch
        XCTAssertTrue(submissions.waitForExistence(timeout: 5))
        XCTAssertEqual(submissions.label, "1")
        releaseReview()
        XCTAssertTrue(waitFor(timeout: 20) { approve.label == "Approved" })
    }

    func testIssue162ApprovalShowsAProgressBarWhileSubmitting() {
        launchWithHeldReview()
        openCheckout()
        app.buttons["pr-files-changed"].tap()
        XCTAssertTrue(app.buttons["diff-files"].waitForExistence(timeout: 5))
        submitIssue162Approval()
        assertIssue162PendingBar()
    }

    func testIssue162ApprovalWithANoteShowsAProgressBarOnThePRPage() {
        launchWithHeldReview()
        openCheckout()
        submitIssue162Approval(note: "Sample approval note.")
        assertIssue162PendingBar()
    }

    func testIssue162ApprovalAfterSwipingToReviewShowsAProgressBar() {
        launchWithHeldReview()
        let row = app.staticTexts[checkout]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.swipeRight()
        let review = app.buttons["pr-swipe-review"].firstMatch
        XCTAssertTrue(waitForHittable(review))
        review.tap()
        assertOnDiffWithKeyLinesOpen()
        if !isWide {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5)).tap()
        }
        submitIssue162Approval()
        assertIssue162PendingBar()
    }

    func testIssue162ApprovalFromTheAskSheetShowsAProgressBarInTheSheet() {
        launchWithHeldReview(["-PRHubIssue162ApprovalDraft"])
        openCheckout()
        let ask = app.buttons["pr-ask"].firstMatch
        XCTAssertTrue(waitForHittable(ask))
        ask.tap()
        let post = app.buttons["Post review"].firstMatch
        XCTAssertTrue(waitForHittable(post))
        post.tap()
        let done = app.buttons["Done"].firstMatch
        XCTAssertTrue(done.exists, "The Ask sheet remains open after posting")
        assertIssue162PendingBar(below: done)
    }

    /// Each launch gets its own signal, including retries. The fixture waits while XCTest reads the pending UI.
    private let reviewResponse = "app.prhub.tests.review.\(UUID().uuidString)"

    private func launchWithHeldReview(_ arguments: [String] = []) {
        app.launchEnvironment["PRHubReviewResponse"] = reviewResponse
        launch(arguments)
    }

    private func releaseReview() {
        XCTAssertEqual(notify_post(reviewResponse), UInt32(NOTIFY_STATUS_OK))
    }

    private func submitIssue162Approval(note: String? = nil) {
        let approve = app.buttons["pr-review-approve"].firstMatch
        XCTAssertTrue(waitForHittable(approve))
        approve.tap()
        let send = app.buttons["inline-composer-send"].firstMatch
        XCTAssertTrue(waitForHittable(send))
        if let note {
            let field = app.descendants(matching: .any)["inline-composer-field"].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            type(note, into: field)
        }
        send.tap()
    }

    private func assertIssue162PendingBar(below sheetToolbar: XCUIElement? = nil) {
        let toasts = app.descendants(matching: .any).matching(identifier: "pr-review-toast")
        let toast = toasts.firstMatch
        // A full count during the diff-to-list transition can consume the entire polling window.
        XCTAssertTrue(toast.waitForExistence(timeout: 5), "The approval toast appears")
        XCTAssertTrue(waitFor { toasts.count == 1 }, "There is exactly one approval toast")
        if let sheetToolbar {
            XCTAssertGreaterThan(toast.frame.minY, sheetToolbar.frame.midY, "The toast appears inside Ask")
        }
        let words = toast.descendants(matching: .any)["pr-review-toast-words"].firstMatch
        let indicator = toast.descendants(matching: .any)["pr-review-toast-pending-bar"].firstMatch
        XCTAssertEqual(words.label, "Submitting review…")
        XCTAssertTrue(indicator.waitForExistence(timeout: 2), "The pending approval has an accessible progress bar")
        XCTAssertEqual(indicator.label, "Submission in progress")
        XCTAssertGreaterThan(indicator.frame.height, 0)
        XCTAssertGreaterThan(indicator.frame.width, indicator.frame.height)
        XCTAssertGreaterThanOrEqual(indicator.frame.width, toast.frame.width / 2)
        XCTAssertEqual(words.label, "Submitting review…", "Check the indicator before approval is confirmed")
        releaseReview()
        XCTAssertTrue(waitFor(timeout: 20) { words.label == "Approved" }, "The review lands after the response")
        XCTAssertTrue(waitFor { !indicator.exists }, "The pending bar ends after confirmation")
    }

    func testSwipingARowRightOffersReviewChanges() throws {
        launch()
        let row = app.staticTexts[checkout]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.swipeRight()
        let review = app.buttons["pr-swipe-review"].firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 3))
        try picture("nav-swipe-review")
        review.tap()
        assertOnDiffWithKeyLinesOpen()
        backToThePRThenTheList()
    }

    func testARowsMenuOpensReviewsAndLinks() throws {
        launch()
        let row = app.staticTexts[checkout]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.press(forDuration: 1.2)
        for item in ["pr-menu-open", "pr-menu-review", "pr-menu-github", "pr-menu-copy"] {
            XCTAssertTrue(app.buttons[item].waitForExistence(timeout: 3), item)
        }
        try picture("nav-row-menu")
        app.buttons["pr-menu-review"].tap()
        assertOnDiffWithKeyLinesOpen()
    }

    /// The wide layout in each orientation: the PR beside the list, then the diff across the width with its panel as a
    /// column, the keyboard's shortcuts, and Back to the list beside the PR.
    func testOnAWideScreenInPortrait() throws {
        try wideLayout(.portrait)
    }

    func testOnAWideScreenInLandscape() throws {
        XCUIDevice.shared.appearance = .dark
        try wideLayout(.landscapeLeft)
    }

    /// One launch each: a second launch in the same test gets no hardware keys.
    private func wideLayout(_ orientation: UIDeviceOrientation) throws {
        do {
            XCUIDevice.shared.orientation = orientation
            launch()
            try XCTSkipUnless(isWide, "a regular width only")
            let name = orientation == .portrait ? "portrait" : "landscape"
            let row = app.staticTexts[checkout]
            XCTAssertTrue(row.waitForExistence(timeout: 10))
            row.tap()
            XCTAssertTrue(waitForHittable(app.buttons["pr-review-changes"]))
            try picture("nav-wide-pr-\(name)")
            let listRow = app.buttons["pr-row-review-\(checkoutRef)"]
            XCTAssertTrue(waitFor { [self] in isBeside(listRow) }, "the list stays beside the PR")
            XCTAssertFalse(app.navigationBars.buttons["BackButton"].exists, "not pushed over it")

            app.buttons["pr-review-changes"].tap()
            XCTAssertTrue(app.buttons["diff-files"].waitForExistence(timeout: 5))
            XCTAssertTrue(waitFor { [self] in !isBeside(listRow) }, "the diff takes the list's room")
            XCTAssertTrue(app.buttons["key-lines-context-100"].waitForExistence(timeout: 3), "the panel is a column")
            try picture("nav-wide-diff-\(name)")
            let window = app.windows.firstMatch
            // The Simulator can drop the first hardware key after a launch.
            window.typeKey(XCUIKeyboardKey.shift, modifierFlags: [])

            window.typeKey("0", modifierFlags: [.command, .option])
            XCTAssertTrue(waitFor { [self] in !app.buttons["key-lines-context-100"].exists }, "⌥⌘0 puts the panel away")
            window.typeKey("0", modifierFlags: [.command, .option])
            XCTAssertTrue(app.buttons["key-lines-context-100"].waitForExistence(timeout: 3), "and brings it back")
            window.typeKey(.downArrow, modifierFlags: [.command, .option])

            app.back()
            XCTAssertTrue(waitForHittable(app.buttons["pr-review-changes"]), "Back is the PR")
            XCTAssertTrue(waitFor { [self] in isBeside(listRow) }, "with the list beside it again")
        }
    }

    /// A narrow Split View or Slide Over is a compact width: the phone's stack, on any screen.
    func testANarrowSplitViewKeepsThePhonesStack() throws {
        XCUIDevice.shared.appearance = .dark
        launch(["-PRHubCompactWidth"])
        let row = app.staticTexts[checkout]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(waitForHittable(app.buttons["pr-review-changes"]))
        XCTAssertTrue(app.navigationBars.buttons["BackButton"].waitForExistence(timeout: 3), "pushed over the list")
        app.buttons["pr-files-changed"].tap()
        XCTAssertTrue(app.buttons["diff-files"].waitForExistence(timeout: 5))
        try picture("nav-compact-diff")
        XCTAssertFalse(app.buttons["key-lines-context-100"].exists, "the panel is over the diff, shut")
        backToThePRThenTheList()
    }

    // MARK: - Helpers

    /// Key repeat is off in the app these tests launch. A key that is held repeats its shortcut, as on any iPad, and
    /// XCUITest does not say how long it holds a key: on a slow Mac a typed ⌥⌘0 was held past the repeat delay, the
    /// panel's shortcut fired twice, and the panel was back where it began (run 45746123293; 1 press in 400 on
    /// GitHub's Macs). The arguments are the system's own switch, for this launch only.
    private func launch(_ arguments: [String] = []) {
        app.terminate()
        app.launchArguments = ["-PRHubPaired", "-KeyRepeatEnabled", "<false/>"] + arguments
        app.launch()
    }

    /// The PRs tab lays out side by side: the list's row is still on screen with a PR open.
    private var isWide: Bool {
        app.windows.firstMatch.horizontalSizeClass == .regular
            && !app.launchArguments.contains("-PRHubCompactWidth")
    }

    private func openCheckout() {
        let row = app.staticTexts[checkout]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(app.buttons["pr-review-changes"].waitForExistence(timeout: 5))
    }

    private func assertOnDiffWithKeyLinesOpen() {
        XCTAssertTrue(app.buttons["diff-files"].waitForExistence(timeout: 5), "on the diff")
        XCTAssertTrue(app.buttons["key-lines-context-100"].waitForExistence(timeout: 5), "with Key lines open")
    }

    private func backToThePRThenTheList() {
        if !isWide, app.buttons["key-lines-context-100"].exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5)).tap()
        }
        app.back()
        XCTAssertTrue(waitForHittable(app.buttons["pr-review-changes"]), "Back from the diff is the PR")
        if !isWide {
            app.back()
            XCTAssertTrue(waitForHittable(app.staticTexts[checkout]), "then the list")
        }
    }

    /// On screen, in the window's left half: the list's column.
    /// Read from one snapshot: the list can replace its rows while the PR opens. The caller's predicate retries
    /// a stale snapshot instead of nesting another waiter or querying exists and frame from different snapshots.
    private func isBeside(_ row: XCUIElement) -> Bool {
        let window = app.windows.firstMatch.frame
        guard let frame = try? row.snapshot().frame else {
            return false
        }
        return frame.minX >= window.minX && frame.maxX < window.midX
    }

    private func picture(_ name: String) throws {
        let look = XCUIDevice.shared.appearance == .dark ? "dark" : "light"
        recordScreenshot("\(name)-\(look)")
    }
}

extension PRKitNavigationUITests {
    func testIssue162ApprovalReturnsToTheListWithProgressUntilConfirmed() throws {
        launchWithHeldReview()
        openCheckout()
        app.buttons["pr-files-changed"].tap()
        XCTAssertTrue(app.buttons["diff-files"].waitForExistence(timeout: 5), "PR detail's diff opens")

        submitIssue162Approval()

        let list = app.segmentedControls["pr-list-page"].firstMatch
        XCTAssertTrue(waitFor { !app.buttons["diff-files"].exists && !app.buttons["pr-review-changes"].exists },
                      "Submitting approval leaves both the diff and the PR")
        XCTAssertTrue(list.waitForExistence(timeout: 5), "The main PR list is visible")
        XCTAssertTrue(app.staticTexts[checkout].firstMatch.exists, "The PR being reviewed is on the list")

        let indicator = app.descendants(matching: .any)["pr-review-toast-pending-bar"].firstMatch
        XCTAssertTrue(indicator.waitForExistence(timeout: 3), "The returned-to list shows pending review progress")
        // Read all the frames from one snapshot while the review is still pending.
        let nodes = try flattenedSnapshot(app.snapshot())
        let indicators = nodes.filter { $0.identifier == "pr-review-toast-pending-bar" }
        XCTAssertEqual(indicators.count, 1, "Only the visible list hosts the pending progress")
        let indicatorFrame = try XCTUnwrap(indicators.first).frame
        let listFrame = try XCTUnwrap(nodes.first { $0.identifier == "pr-list-page" }).frame
        let toastFrame = try XCTUnwrap(nodes.first { $0.identifier == "pr-review-toast" }).frame
        XCTAssertGreaterThan(indicatorFrame.width, indicatorFrame.height)
        XCTAssertFalse(toastFrame.isEmpty)
        XCTAssertFalse(listFrame.isEmpty)
        XCTAssertTrue(
            (listFrame.minX ... listFrame.maxX).contains(indicatorFrame.midX),
            "The progress bar belongs to the PR list column"
        )
        XCTAssertFalse(toastFrame.intersects(listFrame), "Review progress leaves the list picker unobscured")

        let listBar = try XCTUnwrap(nodes.first {
            $0.elementType == .navigationBar && !$0.frame.isEmpty
                && ($0.frame.minX ... $0.frame.maxX).contains(listFrame.midX)
        }, "The PRs navigation bar and title are visible")
        XCTAssertFalse(listBar.frame.isEmpty)
        XCTAssertFalse(toastFrame.intersects(listBar.frame), "Review progress leaves the PRs title and toolbar unobscured")
        let tabs = try [PRHubPlace.prs, .search, .settings].map { place in
            try XCTUnwrap(nodes.first { $0.identifier == place.rawValue })
        }
        for tab in tabs {
            XCTAssertFalse(tab.frame.isEmpty)
            XCTAssertFalse(toastFrame.intersects(tab.frame), "Review progress leaves the tabs unobscured")
        }

        let pendingScreenshot = XCUIScreen.main.screenshot()
        // A backing that paints outside its frame can hide the large title without intersecting it in accessibility.
        let title = flattenedSnapshot(listBar).first { node in
            node.elementType == .staticText && node.label == "PRs"
                && !tabs.contains { $0.frame.intersects(node.frame) }
        }
        if let title {
            XCTAssertFalse(toastFrame.intersects(title.frame), "Review progress leaves the PRs title unobscured")
            XCTAssertTrue(hasVisibleTitle(title.frame, in: pendingScreenshot), "The PRs title is visibly drawn")
        } else if isWide {
            XCTFail("The regular-width list has a visible PRs title")
        }
        let pendingAttachment = XCTAttachment(screenshot: pendingScreenshot)
        pendingAttachment.name = "issue162-list-review-pending"
        pendingAttachment.lifetime = .keepAlways
        add(pendingAttachment)

        let words = app.descendants(matching: .any)["pr-review-toast-words"].firstMatch
        releaseReview()
        XCTAssertTrue(waitFor(timeout: 25) { words.label == "Approved" }, "GitHub's simulated response confirms the review")
        XCTAssertTrue(waitFor { !indicator.exists }, "The pending bar ends after confirmation")
        recordScreenshot("issue162-list-review-confirmed")
    }

    private func hasVisibleTitle(_ frame: CGRect, in screenshot: XCUIScreenshot) -> Bool {
        guard let image = screenshot.image.cgImage, !frame.isEmpty else {
            return false
        }
        let screen = app.frame
        let scaleX = CGFloat(image.width) / screen.width
        let scaleY = CGFloat(image.height) / screen.height
        let titleRect = CGRect(
            x: (frame.minX - screen.minX) * scaleX, y: (frame.minY - screen.minY) * scaleY,
            width: frame.width * scaleX, height: frame.height * scaleY
        ).integral
        guard let title = image.cropping(to: titleRect) else {
            return false
        }
        // A blank title has no contrast; visible text has both light and dark pixels.
        let size = 16
        var pixels = [UInt8](repeating: 0, count: size * size)
        return pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: size, height: size, bitsPerComponent: 8,
                bytesPerRow: size, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else {
                return false
            }
            context.draw(title, in: CGRect(x: 0, y: 0, width: size, height: size))
            let samples = buffer.bindMemory(to: UInt8.self)
            return (Int(samples.max() ?? 0) - Int(samples.min() ?? 0)) > 80
        }
    }

    private func flattenedSnapshot(_ node: any XCUIElementSnapshot) -> [any XCUIElementSnapshot] {
        [node] + node.children.flatMap { flattenedSnapshot($0) }
    }
}

/// Waiting for an element to take a tap.
private extension PRKitNavigationUITests {
    /// Hittable, asked once the element holds its frame across two snapshots 0.2 s apart. Asked while the page still
    /// moved in, XCTest recorded "Failed to determine hittability … Activation point invalid" as a failure, not as
    /// false (test-ui-prkit 53306183863, iPad Pro 13). A timeout attaches the frame, the window and the tree.
    func waitForHittable(_ element: XCUIElement, timeout: TimeInterval = 10) -> Bool {
        var last: CGRect?
        let isHittable = waitFor(timeout: timeout) {
            guard let frame = try? element.snapshot().frame, !frame.isEmpty else {
                last = nil
                return false
            }
            defer { last = frame }
            guard frame == last else {
                // With waitFor's own 0.1 s, the next snapshot comes 0.2 s after this one.
                RunLoop.current.run(until: Date.now.addingTimeInterval(0.1))
                return false
            }
            return element.isHittable
        }
        if !isHittable {
            let frame = (try? element.snapshot().frame).map { "\($0)" } ?? "no snapshot"
            let tree = XCTAttachment(string: """
            \(element)
            frame \(frame), window \(app.windows.firstMatch.frame)

            \(app.debugDescription)
            """)
            tree.name = "not hittable"
            tree.lifetime = .keepAlways
            add(tree)
        }
        return isHittable
    }
}
