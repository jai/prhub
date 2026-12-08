import XCTest

/// Re-tapping the active tab pops that tab to its root (and preserves every tab's stack when switching tabs) across
/// compact and regular widths.
@MainActor
final class PRHubTabReselectUITests: PRHubUITestCase {
    private let checkout = "Show a retry button when checkout fails"
    private let checkoutRef = "acme/web#412"
    private let feedbackTitle = "Open a PR's Linear ticket from its page"
    private let feedbackReply = "Shipped in build 310"

    func testRetappingPRsTabPopsToRootOnCompactAndDetailRootOnRegularWidth() {
        app.launchArguments = ["-PRHubPaired", "-PRHubFeedback"]
        app.launch()

        let row = app.staticTexts[checkout].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), "PR list loads")
        row.tap()
        let reviewChanges = app.buttons["pr-review-changes"].firstMatch
        XCTAssertTrue(reviewChanges.waitForExistence(timeout: 10), "PR detail opens")

        if app.isWide {
            let listRow = app.buttons["pr-row-review-\(checkoutRef)"].firstMatch
            XCTAssertTrue(listRow.waitForExistence(timeout: 5), "PR list stays beside detail on regular width")

            app.buttons["pr-files-changed"].firstMatch.tap()
            let diffFiles = app.buttons["diff-files"].firstMatch
            XCTAssertTrue(diffFiles.waitForExistence(timeout: 10), "Diff pushes over selected PR")
            recordScreenshot("tab-reselect-regular-in-diff")

            // Switching tabs preserves the pushed diff on PRs.
            app.go(to: .settings)
            XCTAssertTrue(app.scrollViews["prhub-settings"].waitForExistence(timeout: 5), "Settings opens")
            app.go(to: .prs)
            XCTAssertTrue(diffFiles.waitForExistence(timeout: 5), "Diff stays open after tab switch")

            // Re-tapping PRs clears the detail stack back to the selected PR without blanking detail or hiding sidebar.
            app.go(to: .prs)
            XCTAssertTrue(waitFor(timeout: 8) { !diffFiles.exists }, "Re-tap pops diff")
            XCTAssertTrue(reviewChanges.waitForExistence(timeout: 5), "Selected PR stays visible")
            XCTAssertTrue(listRow.waitForExistence(timeout: 5), "PR list sidebar stays visible")
            recordScreenshot("tab-reselect-regular-popped-to-pr")

            // Re-tapping PRs again at the selected PR's root does not blank the detail pane.
            app.go(to: .prs)
            XCTAssertTrue(reviewChanges.waitForExistence(timeout: 5), "Second re-tap does not blank detail pane")
            XCTAssertTrue(listRow.waitForExistence(timeout: 5), "PR list sidebar stays visible")
            return
        }

        recordScreenshot("tab-reselect-compact-in-pr")

        // Switching tabs preserves the pushed PR.
        app.go(to: .settings)
        XCTAssertTrue(app.scrollViews["prhub-settings"].waitForExistence(timeout: 5), "Settings opens")
        app.go(to: .prs)
        XCTAssertTrue(reviewChanges.waitForExistence(timeout: 5), "PR stays pushed after tab switch")

        // Re-tapping PRs pops back to the PR list.
        app.go(to: .prs)
        XCTAssertTrue(waitFor(timeout: 8) { !reviewChanges.exists }, "Re-tap pops pushed PR")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "PR list is visible again")
        recordScreenshot("tab-reselect-compact-popped-list")

        // Re-tapping PRs from a deeper stack (PR -> Diff) pops straight to the PR list.
        row.tap()
        XCTAssertTrue(reviewChanges.waitForExistence(timeout: 10), "PR opens again")
        app.buttons["pr-files-changed"].firstMatch.tap()
        let diffFiles = app.buttons["diff-files"].firstMatch
        XCTAssertTrue(diffFiles.waitForExistence(timeout: 10), "Diff opens")
        app.go(to: .prs)
        XCTAssertTrue(waitFor(timeout: 8) { !diffFiles.exists && !reviewChanges.exists }, "Re-tap pops diff and PR")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "PR list is visible after popping deep stack")
    }

    func testRetappingCompactWidthOverridePopsPRToRoot() {
        app.launchArguments = ["-PRHubPaired", "-PRHubCompactWidth"]
        app.launch()

        let row = app.staticTexts[checkout].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), "PR list loads in compact width")
        row.tap()
        let reviewChanges = app.buttons["pr-review-changes"].firstMatch
        XCTAssertTrue(reviewChanges.waitForExistence(timeout: 10), "PR pushes over list in compact width")

        app.go(to: .prs)
        XCTAssertTrue(waitFor(timeout: 8) { !reviewChanges.exists }, "Re-tap pops pushed PR in compact override")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "PR list is visible again")
    }

    func testRetappingFeedbackTabPopsConversationOnCompactAndKeepsSelectionOnRegularWidth() {
        app.launchArguments = ["-PRHubPaired", "-PRHubFeedback"]
        app.launch()

        app.go(to: .feedback)
        let threadRow = app.staticTexts[feedbackTitle].firstMatch
        XCTAssertTrue(threadRow.waitForExistence(timeout: 10), "Feedback list loads")
        threadRow.tap()

        let reply = app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] %@", feedbackReply)).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 10), "Feedback conversation opens")

        // Switching away and back preserves the open conversation.
        app.go(to: .prs)
        XCTAssertTrue(app.staticTexts[checkout].firstMatch.waitForExistence(timeout: 5), "PRs tab shows")
        app.go(to: .feedback)
        XCTAssertTrue(reply.waitForExistence(timeout: 5), "Conversation stays open after tab switch")

        // Re-tapping Feedback pops to the thread list on compact and keeps the selected conversation on regular width.
        app.go(to: .feedback)
        if app.isWide {
            XCTAssertTrue(reply.waitForExistence(timeout: 5), "Regular split keeps selected feedback conversation")
            XCTAssertTrue(app.buttons["feedback-new"].firstMatch.exists, "Feedback sidebar stays visible")
        } else {
            XCTAssertTrue(waitFor(timeout: 8) { !reply.exists }, "Re-tap pops pushed feedback conversation")
            XCTAssertTrue(threadRow.waitForExistence(timeout: 5), "Feedback list is visible again")
            XCTAssertTrue(app.buttons["feedback-new"].firstMatch.exists, "New feedback button is visible")

            // Tapping the same thread again still opens cleanly (internal NavigationStack path stayed in sync).
            threadRow.tap()
            XCTAssertTrue(reply.waitForExistence(timeout: 10), "Re-opening the same feedback conversation succeeds")
        }
    }
}
