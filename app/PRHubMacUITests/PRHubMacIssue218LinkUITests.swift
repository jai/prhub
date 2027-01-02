import XCTest

/// jai/prhub#218 on the Mac: a link in an Ask answer closes the Ask sheet onto the PR's page, scrolled to the comment it
/// names and marked, or opens the other PR it names. Before, the PR was pushed under the sheet and the click did
/// nothing anyone could see. The answer's words are selectable on the Mac (#193): a click on a link still opens it.
///
/// Each link is clicked as a pointer does, at a point on its last line. XCUITest's own `click()` refuses these links:
/// AgentChatKit lays its selection surface over selectable text, so a hit test there finds the surface, not the link,
/// and the link reads as not hittable. A pointer click reaches that surface, whose text view opens the link.
@MainActor
final class PRHubMacIssue218LinkUITests: PRHubMacUITestCase {
    private let threadWords = "Stop retrying after three tries."

    private func openPR() {
        app.launchArguments = [
            "-ApplePersistenceIgnoreState", "YES", "-PRHubAskState", "active", "-PRHubPaired", "-PRHubIssue218Links",
        ]
        app.launch()
        let card = app.buttons.matching(
            NSPredicate(format: "label CONTAINS %@", "Show a retry button when checkout fails")
        ).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 30))
        app.activate()
        card.click()
        XCTAssertTrue(app.buttons["pr-review-changes"].waitForExistence(timeout: 15))
    }

    private func openAsk() {
        openPR()
        app.buttons["pr-ask"].click()
        let bubble = app.descendants(matching: .any)["pr-ask-assistant-bubble"].firstMatch
        XCTAssertTrue(bubble.waitForExistence(timeout: 10), "the answer with the links")
    }

    private func link(containing words: String) -> XCUIElement {
        let link = app.links.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 5), "a link with \(words)")
        return link
    }

    /// Just inside the start of the link's last line, after scrolling the pane the link is in to it. A wrapped link's
    /// first line can start partway across; its last line starts at the text's edge. This assumes left-to-right text
    /// (the fixture is English) and a last line longer than a twentieth of the link.
    private func click(_ link: XCUIElement) {
        let pane = app.scrollViews.containing(.link, identifier: link.identifier).firstMatch
        XCTAssertTrue(pane.exists, "the scroll view the link is in")
        for _ in 0 ..< 3 where !pane.frame.contains(link.frame) {
            pane.scroll(byDeltaX: 0, deltaY: pane.frame.midY - link.frame.midY)
        }
        XCTAssertTrue(pane.frame.contains(link.frame), "the link is in sight: \(link.frame) in \(pane.frame)")
        link.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.65)).click()
    }

    private func words(_ text: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", text, text)).firstMatch
    }

    private func assertAskClosed() {
        let bubble = app.descendants(matching: .any)["pr-ask-assistant-bubble"].firstMatch
        XCTAssertTrue(bubble.waitForNonExistence(timeout: 5), "the click closes Ask: before #218 it stayed up")
    }

    private func assertLinkedCommentShown() {
        let mark = app.descendants(matching: .any)["pr-linked-comment"].firstMatch
        XCTAssertTrue(mark.waitForExistence(timeout: 5), "the linked comment is marked")
        let window = app.windows.firstMatch.frame
        XCTAssertTrue(window.intersects(mark.frame), "and scrolled into the window")
    }

    func testIssue218AskLinkToAReviewCommentShowsItOnThePRPage() {
        openAsk()
        click(link(containing: "discussion_r5001"))
        assertAskClosed()
        assertLinkedCommentShown()
        XCTAssertTrue(words(threadWords).waitForExistence(timeout: 5), "the link unfolds the resolved thread")
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = "issue218-mac-ask-link-shows-thread"
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testIssue218AskLinkToAnotherPROpensThatPR() {
        openAsk()
        click(link(containing: "acme/mobile/pull/57"))
        assertAskClosed()
        // The PR page's reference line, "acme/mobile#57 · opened …".
        let reference = app.staticTexts.matching(
            NSPredicate(format: "identifier == %@ AND label BEGINSWITH %@", "pr-reference", "acme/mobile#57")
        ).firstMatch
        XCTAssertTrue(reference.waitForExistence(timeout: 10), "the other PR is on screen")
        let titled = app.windows.matching(NSPredicate(format: "title == %@", "acme/mobile#57")).firstMatch
        XCTAssertTrue(titled.waitForExistence(timeout: 5), "on top: the window takes the PR's title, as it had acme/web#412")
    }

    func testIssue218DescriptionLinkToACommentShowsIt() {
        openPR()
        click(link(containing: "the question on this PR"))
        assertLinkedCommentShown()
    }
}
