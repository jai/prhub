import XCTest

/// jai/prhub#234 on the Mac: an approval says Approved as soon as GitHub has it, with no detail back, and the open PR
/// then shows the review in its conversation with no reopen, once the Worker's read-back moves the PR's row (the
/// fixture's `-PRHubConfirmedReview`, a second after the answer). Pictures stay in the test's result bundle.
@MainActor
final class PRHubMacIssue234ConfirmedReviewUITests: PRHubMacUITestCase {
    /// The app's window alone, never the whole screen.
    private func picture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func waitFor(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date.now.addingTimeInterval(timeout)
        while !condition() {
            guard Date.now < deadline else {
                return false
            }
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.2))
        }
        return true
    }

    /// Not `async`: with `continueAfterFailure` off, a failed assertion in an async test never returned.
    func testIssue234ApprovedAtOnceThenTheTimelineUpdatesWithNoReopen() {
        // No windows of an earlier run. First, so it is read as a pair.
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-PRHubPaired", "-PRHubConfirmedReview"]
        app.launch()
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Show a retry button when checkout fails"))
            .firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 30), "the sample PR's card")
        app.activate()
        card.click()
        XCTAssertTrue(app.buttons["pr-review-changes"].firstMatch.waitForExistence(timeout: 15), "the PR's page")

        // The conversation, newest first under its order button, where the review comes in.
        let order = app.buttons["pr-conversation-order"].firstMatch
        let page = app.scrollViews.containing(.button, identifier: "pr-conversation-order").firstMatch
        for _ in 0 ..< 8 {
            guard !order.isHittable else {
                break
            }
            page.scroll(byDeltaX: 0, deltaY: -300)
        }
        XCTAssertTrue(order.isHittable, "the conversation")
        // The conversation's heading counts its entries: it moves only when the timeline has the review. The toast and
        // the review and triage bars say Approved at GitHub's yes, with no new detail, so they prove nothing here.
        let heading = app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@ OR value BEGINSWITH %@", "Conversation ·", "Conversation ·")
        ).firstMatch
        XCTAssertTrue(heading.exists, "the conversation's heading")
        // The Mac's static text holds its words in its value, or in its label.
        let words = { heading.label.isEmpty ? heading.value as? String ?? "" : heading.label }
        let before = words()

        let approve = app.buttons["pr-review-approve"].firstMatch
        XCTAssertTrue(approve.waitForExistence(timeout: 5), "Approve")
        approve.click()
        let send = app.buttons["inline-composer-send"].firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 5), "the review's box")
        send.click()
        XCTAssertTrue(approve.wait(for: \.label, toEqual: "Approved", timeout: 10), "Approved at GitHub's yes")
        picture("mac-issue234-approved")

        XCTAssertTrue(
            waitFor(timeout: 15) { heading.exists && words() != before },
            "the conversation shows the review with no reopen (\(before) before)"
        )
        XCTAssertTrue(order.exists, "still on the PR")
        picture("mac-issue234-timeline")
    }
}
