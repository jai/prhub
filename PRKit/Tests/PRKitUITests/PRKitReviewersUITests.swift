import XCTest

/// Adding and removing requested reviewers on a real iOS/iPadOS screen over the sample PR `acme/web#412`, which starts
/// with submitted reviewer `ada-l` (Commented) and pending reviewers `grace-h` and `octocat` (Waiting).
@MainActor
final class PRKitReviewersUITests: PRHubUITestCase {
    private let checkout = "Show a retry button when checkout fails"

    @MainActor override func setUp() async throws {
        try await super.setUp()
        XCUIDevice.shared.orientation = .portrait
    }

    func testPendingReviewerCanBeRemovedAndSuggestedOrTypedReviewerCanBeAdded() {
        app.launch(["-PRHubPaired", "-prhubAlertsDeclined", "YES"], appearance: .light)
        app.openPR(checkout)

        let header = app.buttons["reviewers-header"].firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 10), "Reviews header in status card")
        header.tap()

        // Submitted row (`ada-l`) has no remove button; pending rows (`grace-h`, `octocat`) do.
        let removeGrace = app.buttons["remove-reviewer-grace-h"].firstMatch
        let removeOctocat = app.buttons["remove-reviewer-octocat"].firstMatch
        let removeAda = app.buttons["remove-reviewer-ada-l"].firstMatch
        XCTAssertTrue(removeGrace.waitForExistence(timeout: 5), "remove control on pending reviewer grace-h")
        XCTAssertTrue(removeOctocat.exists, "remove control on pending reviewer octocat")
        XCTAssertFalse(removeAda.exists, "submitted reviewer has no remove control")
        recordScreenshot("pr-reviewers-before-light")

        // Remove pending reviewer `grace-h`.
        removeGrace.tap()
        XCTAssertTrue(waitFor { !removeGrace.exists }, "grace-h leaves pending reviewers immediately")
        XCTAssertTrue(removeOctocat.exists, "other pending reviewer stays")
        recordScreenshot("pr-reviewers-removed-light")

        // Open Add reviewer picker: `alice` is suggested, `ada-l` is re-requestable, `octocat` (pending) is excluded.
        let addButton = app.buttons["pr-reviewers-add"].firstMatch
        XCTAssertTrue(addButton.waitForExistence(timeout: 5), "Add reviewer button")
        addButton.tap()

        let aliceOption = element("pr-reviewer-option-alice")
        XCTAssertTrue(aliceOption.waitForExistence(timeout: 5), "suggested collaborator alice")
        XCTAssertTrue(waitFor { aliceOption.isHittable }, "alice option is hittable")
        app.waitForStill(aliceOption)
        XCTAssertFalse(element("pr-reviewer-option-octocat").exists, "already-pending reviewer excluded")
        XCTAssertTrue(element("pr-reviewer-option-ada-l").exists, "submitted reviewer can be re-requested")
        recordScreenshot("pr-reviewers-picker-light")

        // Pick `alice`: picker stays open for multi-add and removes `alice` from suggestions immediately.
        aliceOption.tap()
        XCTAssertTrue(waitFor { !aliceOption.exists }, "alice leaves suggestions once requested")

        // Type a handle not in suggestions (`@charlie`) in the same picker visit.
        let search = app.textFields["pr-reviewers-search"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5), "reviewer search / handle field")
        XCTAssertTrue(waitFor { search.isHittable }, "search field is hittable")
        app.waitForStill(search)
        search.tap()
        search.typeText("@charlie")

        let directCharlie = app.buttons["pr-reviewer-direct-charlie"].firstMatch
        XCTAssertTrue(directCharlie.waitForExistence(timeout: 5), "direct handle row for @charlie")
        XCTAssertTrue(waitFor { directCharlie.isHittable }, "direct handle row is hittable")
        app.waitForStill(directCharlie)
        directCharlie.tap()
        XCTAssertTrue(waitFor { !directCharlie.exists }, "direct handle row clears after request")

        let close = app.buttons["pr-reviewers-close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 5), "Close button in picker")
        close.tap()

        let removeAlice = app.buttons["remove-reviewer-alice"].firstMatch
        let removeCharlie = app.buttons["remove-reviewer-charlie"].firstMatch
        XCTAssertTrue(removeAlice.waitForExistence(timeout: 5), "alice added as pending reviewer")
        XCTAssertTrue(removeCharlie.waitForExistence(timeout: 5), "typed handle charlie added as pending reviewer")
        recordScreenshot("pr-reviewers-added-light")
    }

    func testReviewersCardAndPickerInDarkMode() {
        app.launch(["-PRHubPaired", "-prhubAlertsDeclined", "YES"], appearance: .dark)
        app.openPR(checkout)

        let header = app.buttons["reviewers-header"].firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 10))
        header.tap()
        XCTAssertTrue(app.buttons["remove-reviewer-grace-h"].firstMatch.waitForExistence(timeout: 5))
        recordScreenshot("pr-reviewers-card-dark")

        app.buttons["pr-reviewers-add"].firstMatch.tap()
        XCTAssertTrue(element("pr-reviewer-option-alice").waitForExistence(timeout: 5))
        recordScreenshot("pr-reviewers-picker-dark")
        app.buttons["pr-reviewers-close"].firstMatch.tap()
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }
}
