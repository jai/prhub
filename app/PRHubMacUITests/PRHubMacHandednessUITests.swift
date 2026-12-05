import XCTest

/// macOS parity for switchable handedness: toolbar toggle, Settings picker, View menu command (⌥⌘H),
/// thumb-zone triage bar alignment, and Files | Key lines diff column placement.
@MainActor
final class PRHubMacHandednessUITests: XCTestCase {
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

    func testHandednessSwitchesDiffPanelAndTriageBarViaToolbarAndShortcut() {
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-PRHubPaired"]
        app.launch()

        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Show a retry button when checkout fails"))
            .firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 30), "sample PR card in queue")
        app.activate()

        let toggle = app.buttons["pr-handedness-toggle"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), "toolbar handedness toggle")
        XCTAssertEqual(toggle.label, "Switch to Left-handed")

        // Switch to Left-handed from the toolbar and open the PR.
        toggle.click()
        XCTAssertEqual(toggle.label, "Switch to Right-handed")
        card.click()

        let reviewTriage = app.buttons["pr-triage-review-changes"].firstMatch
        let askTriage = app.buttons["pr-triage-ask"].firstMatch
        XCTAssertTrue(reviewTriage.waitForExistence(timeout: 15), "triage bar Review button")
        XCTAssertTrue(askTriage.waitForExistence(timeout: 5), "triage bar Ask AI button")
        XCTAssertLessThan(
            reviewTriage.frame.maxX,
            askTriage.frame.maxX,
            "left-handed places Review to the left of Ask AI in the triage bar"
        )

        // Open the diff and confirm the Files | Key lines panel sits on the leading (left) side in Left-handed mode.
        reviewTriage.click()
        let panel = element("diff-panel")
        let table = app.tables.firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 15), "diff panel opens")
        XCTAssertTrue(table.waitForExistence(timeout: 10), "diff table appears")
        XCTAssertLessThanOrEqual(
            panel.frame.maxX,
            table.frame.minX + 2,
            "left-handed places Files | Key lines panel (\(panel.frame)) to the left of the diff (\(table.frame))"
        )

        // Flip back to Right-handed using View → Switch Handedness (⌥⌘H) and confirm the panel moves to the right.
        app.typeKey("h", modifierFlags: [.command, .option])
        var movedRight = false
        for _ in 0 ..< 25 {
            if table.frame.maxX <= panel.frame.minX + 2 {
                movedRight = true
                break
            }
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.2))
        }
        XCTAssertTrue(
            movedRight,
            "right-handed moves Files | Key lines panel (\(panel.frame)) to the right of the diff (\(table.frame))"
        )
    }
}
