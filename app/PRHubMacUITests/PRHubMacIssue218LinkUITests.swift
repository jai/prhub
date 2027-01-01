import XCTest

/// jai/prhub#218 on the Mac: a link in an Ask answer closes the Ask sheet onto the PR's page, scrolled to the comment it
/// names and marked, or opens the other PR it names. Before, the PR was pushed under the sheet and the click did
/// nothing anyone could see. The answer's words are selectable on the Mac (#193): a click on a link still opens it.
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
        link(containing: "discussion_r5001").click()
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
        link(containing: "acme/mobile/pull/57").click()
        assertAskClosed()
        let titled = app.windows.matching(NSPredicate(format: "title == %@", "acme/mobile#57")).firstMatch
        XCTAssertTrue(titled.waitForExistence(timeout: 10), "the other PR is on screen")
    }

    func testIssue218DescriptionLinkToACommentShowsIt() {
        openPR()
        link(containing: "the question on this PR").click()
        assertLinkedCommentShown()
    }
}
