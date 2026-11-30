import XCTest

/// Configuring Ticket Warning Labels in Settings (contains rule, exact rule, and quick-add from seen ticket labels)
/// flags matching Linear tickets on both PR list rows and PR pages, and removing a rule clears the flag live.
@MainActor
final class PRHubTicketWarningLabelsUITests: PRHubUITestCase {
    private let checkout = "Show a retry button when checkout fails"

    @MainActor override func setUp() async throws {
        try await super.setUp()
        XCUIDevice.shared.orientation = .portrait
    }

    func testSettingsTicketWarningLabelsFlagTicketsLive() {
        app.launch(["-PRHubPaired", "-prhubAlertsDeclined", "YES"], appearance: .light)
        app.openPR(checkout)
        XCTAssertTrue(app.buttons["pr-review-changes"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["not-ready"].exists, "no ticket warning rules configured yet")

        // Configure a contains rule and a seen-label exact rule in Settings.
        app.go(to: .settings)
        let input = app.textFields["ticket-warning-input"]
        XCTAssertTrue(app.scrollSettings(to: input), "Ticket warning labels input in Settings")
        XCTAssertTrue(app.staticTexts["ticket-warning-labels-empty"].exists)

        type("not-ready", into: input)
        app.buttons["ticket-warning-add"].tap()
        XCTAssertTrue(app.buttons["ticket-warning-remove-contains:not-ready"].waitForExistence(timeout: 5))

        let seenBlocked = app.buttons["ticket-warning-seen-blocked"]
        XCTAssertTrue(app.scrollSettings(to: seenBlocked))
        seenBlocked.tap()
        XCTAssertTrue(app.buttons["ticket-warning-remove-exact:blocked"].waitForExistence(timeout: 5))

        // Return to the already-open PR: WEB-31 now displays its red warning chip and speaks it in VoiceOver.
        app.go(to: .prs)
        let warningChip = app.descendants(matching: .any)["pr-ticket-warning-WEB-31-not-ready"].firstMatch
        XCTAssertTrue(warningChip.waitForExistence(timeout: 10), "flagged ticket warning chip on PR page")
        let ticketButton = app.buttons["pr-ticket-WEB-31"].firstMatch
        XCTAssertTrue(ticketButton.label.contains("Warning: not-ready"), ticketButton.label)

        // Removing the rule in Settings clears the warning chip live.
        app.go(to: .settings)
        let removeNotReady = app.buttons["ticket-warning-remove-contains:not-ready"]
        XCTAssertTrue(app.scrollSettings(to: removeNotReady, up: false))
        removeNotReady.tap()
        XCTAssertTrue(waitFor { !removeNotReady.exists })

        app.go(to: .prs)
        XCTAssertTrue(waitFor { !warningChip.exists }, "removed rule clears warning chip on PR")
    }
}
