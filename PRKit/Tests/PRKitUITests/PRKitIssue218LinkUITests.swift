import XCTest

/// jai/prhub#218: links in an Ask answer looked like links and did nothing when tapped. Every PR link went to the PR
/// stack, which pushed the PR under the Ask sheet (on the iPad, put it in place of itself), and the sheet stayed up.
/// Now a link to one of this PR's comments closes Ask onto the PR's page, scrolled to the comment and marked; a link
/// to another PR opens it; a link in the description to a comment does the same without pushing the PR over itself.
/// The fixture (`-PRHubIssue218Links`) is the checkout PR with a resolved, folded thread at the foot of its conversation.
@MainActor
final class PRKitIssue218LinkUITests: PRHubUITestCase {
    private let checkout = "Show a retry button when checkout fails"
    /// The linked thread's words, hidden while it is folded.
    private let threadWords = "Stop retrying after three tries."

    override func setUpUI() {
        XCUIDevice.shared.appearance = .light
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-PRHubAskState", "active", "-PRHubPaired", "-PRHubIssue218Links"]
        app.launch()
    }

    func testIssue218AskLinkToAReviewCommentShowsItOnThePRPage() {
        openAsk()
        XCTAssertFalse(app.staticTexts[threadWords].exists, "the thread starts folded")
        let link = tappableLink(containing: "discussion_r5001")
        recordScreenshot("issue218-ask-links")
        link.tap()
        assertAskClosed()
        assertLinkedCommentShown()
        XCTAssertTrue(app.staticTexts[threadWords].waitForExistence(timeout: 5), "the link unfolds the thread")
        recordScreenshot("issue218-ask-link-shows-thread")
        assertOneBackToTheList()
    }

    /// Ask over the diff: on main the PR was pushed over the diff, and the page under it, whose sheet is the same flag,
    /// could show Ask again. The link now leaves the diff for the page and shows the comment there.
    func testIssue218AskLinkFromTheDiffShowsTheCommentOnThePRPage() {
        app.openPR(checkout)
        let files = app.buttons["pr-files-changed"].firstMatch
        XCTAssertTrue(waitFor(timeout: 10) { files.exists && files.isHittable }, "the way into the diff")
        files.tap()
        XCTAssertTrue(app.buttons["diff-files"].waitForExistence(timeout: 10), "on the diff")
        openAskHere()
        tappableLink(containing: "discussion_r5001").tap()
        assertAskClosed()
        XCTAssertTrue(waitFor(timeout: 5) { !app.buttons["diff-files"].exists }, "off the diff, onto the PR's page")
        assertLinkedCommentShown()
        recordScreenshot("issue218-ask-over-diff-link")
    }

    /// A narrow window, as Stage Manager or Split View makes on an iPad (`-PRHubCompactWidth`): the phone's stack,
    /// and Ask as a full-width sheet, as in the screenshot the issue came with.
    func testIssue218AskLinkInACompactIPadWindowShowsTheComment() {
        app.terminate()
        app.launchArguments += ["-PRHubCompactWidth"]
        app.launch()
        openAsk()
        tappableLink(containing: "discussion_r5001").tap()
        assertAskClosed()
        assertLinkedCommentShown()
        recordScreenshot("issue218-compact-ipad-link")
    }

    func testIssue218AskLinkToAnIssueCommentShowsItOnThePRPage() {
        openAsk()
        tappableLink(containing: "issuecomment-4201").tap()
        assertAskClosed()
        assertLinkedCommentShown()
        XCTAssertTrue(app.staticTexts["Should the button say why it failed?"].exists, "the comment is open")
        assertOneBackToTheList()
    }

    func testIssue218AskLinkToAnotherPROpensThatPR() {
        openAsk()
        tappableLink(containing: "acme/mobile/pull/57").tap()
        assertAskClosed()
        let title = app.navigationBars.staticTexts["acme/mobile#57"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10), "the other PR is on screen")
        recordScreenshot("issue218-ask-link-opens-pr")
    }

    func testIssue218DescriptionLinkToACommentShowsItWithoutPushingThePRAgain() {
        app.openPR(checkout)
        XCTAssertTrue(app.buttons["pr-review-changes"].waitForExistence(timeout: 10))
        let link = link(containing: "the question on this PR")
        XCTAssertTrue(link.waitForExistence(timeout: 5), "the description's link")
        reveal(link)
        link.tap()
        recordWhereTheLinkWent()
        assertLinkedCommentShown()
        recordScreenshot("issue218-description-link")
        assertOneBackToTheList()
    }

    func testIssue218LongPressOnAnAskLinkKeepsTheMessageMenu() {
        openAsk()
        tappableLink(containing: "discussion_r5001").press(forDuration: 1.2)
        let copy = app.buttons["bubble-copy"].firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 5), "a long press still offers the message's Copy")
        copy.tap()
        XCTAssertTrue(waitFor { !copy.exists }, "Copy closes the menu")
        XCTAssertTrue(link(containing: "discussion_r5001").waitForExistence(timeout: 5), "Ask is still open")
        XCTAssertFalse(app.descendants(matching: .any)["pr-linked-comment"].exists, "the long press opened nothing")
    }

    // MARK: Steps

    private func openAsk() {
        app.openPR(checkout)
        openAskHere()
    }

    /// Ask AI from the screen on top, the PR or its diff.
    private func openAskHere() {
        let ask = app.buttons["pr-ask"].firstMatch
        XCTAssertTrue(waitFor(timeout: 10) { ask.exists && ask.isHittable }, "Ask AI is in the toolbar")
        ask.tap()
        XCTAssertTrue(waitFor(timeout: 15) { link(containing: "discussion_r5001").exists }, "the answer with the links")
    }

    /// A link by words in its label: an answer's bare link is labelled with the URL.
    private func link(containing words: String) -> XCUIElement {
        app.links.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    }

    /// A link on screen that can be tapped.
    private func tappableLink(containing words: String) -> XCUIElement {
        let link = link(containing: words)
        XCTAssertTrue(link.waitForExistence(timeout: 5), "a link with \(words)")
        XCTAssertTrue(waitFor { link.isHittable }, "\(words) can be tapped")
        return link
    }

    /// Up the PR's page until `element` is clear of the bars.
    private func reveal(_ element: XCUIElement) {
        for _ in 0 ..< 10 {
            guard !app.holdsOnceStill(element, { app.isClearOfBars(element) }) else { break }
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(app.isClearOfBars(element), "on screen")
    }

    /// What a tap on a link did, kept with the result: PR Hub still in front, or GitHub opened in Safari instead.
    private func recordWhereTheLinkWent() {
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        _ = safari.wait(for: .runningForeground, timeout: 2)
        let words = "after the tap: PRHub \(app.state.rawValue), Safari \(safari.state.rawValue) (4 = in front)"
        let note = XCTAttachment(string: words)
        note.name = "issue218-where-the-link-went"
        note.lifetime = .keepAlways
        add(note)
        recordScreenshot("issue218-after-the-tap")
    }

    private func assertAskClosed() {
        let bubble = app.descendants(matching: .any)["pr-ask-assistant-bubble"].firstMatch
        XCTAssertTrue(waitFor(timeout: 5) { !bubble.exists }, "the tap closes Ask: before #218 it stayed up")
    }

    /// The comment's mark is on screen, between the bars.
    private func assertLinkedCommentShown() {
        let mark = app.descendants(matching: .any)["pr-linked-comment"].firstMatch
        XCTAssertTrue(mark.waitForExistence(timeout: 5), "the linked comment is marked")
        app.waitForStill(mark)
        // The mark takes no touches, so `isClearOfBars` (which needs a hittable element) can't judge it.
        let top = app.navigationBars.firstMatch.exists ? app.navigationBars.firstMatch.frame.maxY : 0
        let tabBar = app.tabBars.firstMatch
        let bottom = !app.isWide && tabBar.exists ? tabBar.frame.minY : app.frame.maxY
        XCTAssertGreaterThanOrEqual(mark.frame.minY, top - 1, "scrolled to, below the nav bar")
        XCTAssertLessThanOrEqual(mark.frame.maxY, bottom + 1, "and whole above the tab bar")
    }

    /// The PR was shown once: one Back is the list. A phone only; the iPad's list is beside the PR.
    private func assertOneBackToTheList() {
        guard !app.isWide else {
            return
        }
        app.navigationBars.buttons.firstMatch.tap()
        let row = app.staticTexts[checkout].firstMatch
        XCTAssertTrue(waitFor(timeout: 5) { row.exists && row.isHittable }, "one Back is the list")
        XCTAssertFalse(app.buttons["pr-review-changes"].exists, "no second copy of the PR was under it")
    }
}
