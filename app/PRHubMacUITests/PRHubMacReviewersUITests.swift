import XCTest

/// Adding and removing requested reviewers on macOS over the sample PR `acme/web#412`.
@MainActor
final class PRHubMacReviewersUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        app.terminate()
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    private func picture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Not `async`: with `continueAfterFailure` off, a failed assertion in an async test never returned.
    func testReviewerIsRemovedAndAddedOnMac() {
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-PRHubPaired"]
        app.launch()
        let card = app.buttons.matching(
            NSPredicate(format: "label CONTAINS[c] %@", "Show a retry button when checkout fails")
        ).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 30), "the sample PR's card")
        app.activate()
        card.click()

        let header = element("reviewers-header")
        XCTAssertTrue(header.waitForExistence(timeout: 15), "Reviews header")
        header.click()

        let removeGrace = element("remove-reviewer-grace-h")
        XCTAssertTrue(removeGrace.waitForExistence(timeout: 5), "remove control on pending reviewer grace-h")
        XCTAssertFalse(element("remove-reviewer-ada-l").exists, "submitted reviewer has no remove button")
        picture("mac-reviewers-before")

        removeGrace.click()
        for _ in 0 ..< 50 {
            if !removeGrace.exists {
                break
            }
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.1))
        }
        XCTAssertFalse(removeGrace.exists, "grace-h removed from pending reviewers")
        picture("mac-reviewers-removed")

        let add = element("pr-reviewers-add")
        XCTAssertTrue(add.waitForExistence(timeout: 5), "Add reviewer button")
        add.click()

        let alice = element("pr-reviewer-option-alice")
        XCTAssertTrue(alice.waitForExistence(timeout: 5), "suggested collaborator alice in popover")
        picture("mac-reviewers-picker")
        alice.click()

        for _ in 0 ..< 50 {
            if !alice.exists {
                break
            }
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.1))
        }
        XCTAssertFalse(alice.exists, "alice leaves suggestions once requested")
        let close = element("pr-reviewers-close")
        if close.exists {
            close.click()
        }

        let removeAlice = element("remove-reviewer-alice")
        XCTAssertTrue(removeAlice.waitForExistence(timeout: 5), "alice added as pending reviewer")
        picture("mac-reviewers-added")
    }
}
