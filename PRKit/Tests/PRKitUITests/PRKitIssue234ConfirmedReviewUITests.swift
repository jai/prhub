import XCTest

/// jai/prhub#234: an approval says Approved as soon as GitHub has it, with no detail back, and the open PR then shows
/// the review in its conversation with no reopen, once the Worker's read-back moves the PR's row (the fixture's
/// `-PRHubConfirmedReview`, a second after the answer). Pictures stay in the test's result bundle.
@MainActor
final class PRKitIssue234ConfirmedReviewUITests: PRHubUITestCase {
    private let checkout = "Show a retry button when checkout fails"

    override func setUpUI() {
        XCUIDevice.shared.appearance = .light
        XCUIDevice.shared.orientation = .portrait
    }

    func testIssue234ApprovedAtOnceThenTheTimelineUpdatesWithNoReopen() {
        app.terminate()
        app.launchArguments = ["-PRHubPaired", "-PRHubConfirmedReview", "-KeyRepeatEnabled", "<false/>"]
        app.launch()
        let row = app.staticTexts[checkout]
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the sample PR's row")
        row.tap()
        XCTAssertTrue(app.buttons["pr-review-changes"].waitForExistence(timeout: 5), "the PR's page")

        // The conversation, newest first under its order button, where the review comes in.
        let order = app.buttons["pr-conversation-order"]
        for _ in 0 ..< 8 {
            guard !order.isHittable else {
                break
            }
            app.swipeUp()
        }
        XCTAssertTrue(order.isHittable, "the conversation")
        // The conversation's heading counts its entries: it moves only when the timeline has the review. The toast and
        // the review and triage bars say Approved at GitHub's yes, with no new detail, so they prove nothing here.
        let heading = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Conversation ·")).firstMatch
        XCTAssertTrue(heading.exists, "the conversation's heading")
        let before = heading.label

        let approve = app.buttons["pr-review-approve"]
        for _ in 0 ..< 8 {
            guard !approve.isHittable else {
                break
            }
            app.swipeDown()
        }
        XCTAssertTrue(waitFor { approve.exists && approve.isHittable }, "Approve")
        approve.tap()
        let send = app.buttons["inline-composer-send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5), "the review's box")
        send.tap()
        let words = app.descendants(matching: .any)["pr-review-toast-words"]
        XCTAssertTrue(waitFor(timeout: 10) { words.label == "Approved" }, "Approved at GitHub's yes")
        recordScreenshot("issue234-approved-light")

        for _ in 0 ..< 8 {
            guard !order.isHittable else {
                break
            }
            app.swipeUp()
        }
        XCTAssertTrue(
            waitFor(timeout: 15) { heading.exists && heading.label != before },
            "the conversation shows the review with no reopen (\(before) before)"
        )
        XCTAssertTrue(app.buttons["pr-conversation-order"].exists, "still on the PR")
        recordScreenshot("issue234-timeline-light")
    }
}
