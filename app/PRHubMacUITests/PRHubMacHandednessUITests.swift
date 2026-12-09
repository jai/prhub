import XCTest

/// macOS parity for switchable handedness and PR action reachability: toolbar toggle, View menu shortcut (⇧⌘H),
/// Files | Key lines diff column placement, compact-only thumb triage bar absence, and Next PR via toolbar and
/// Pull Request → Next PR (⌘]).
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

    private func staticText(containing words: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", words, words)).firstMatch
    }

    private func assertThumbTriageBarAbsentAndActionsReachable() {
        XCTAssertFalse(app.buttons["pr-triage-review-changes"].exists, "triage Review button absent on macOS")
        XCTAssertFalse(app.buttons["pr-triage-approve"].exists, "triage Approve button absent on macOS")
        XCTAssertFalse(app.buttons["pr-triage-ask"].exists, "triage Ask AI button absent on macOS")
        XCTAssertFalse(app.buttons["pr-triage-next-pr"].exists, "triage Next PR button absent on macOS")

        XCTAssertTrue(app.buttons["pr-review-changes"].firstMatch.waitForExistence(timeout: 15), "Review changes button")
        XCTAssertTrue(app.buttons["pr-review-approve"].firstMatch.waitForExistence(timeout: 5), "Approve button")
        XCTAssertTrue(app.buttons["pr-ask"].firstMatch.waitForExistence(timeout: 5), "toolbar Ask AI button")
        XCTAssertTrue(app.buttons["pr-next"].firstMatch.waitForExistence(timeout: 5), "toolbar Next PR button")
    }

    func testHandednessDiffPanelNextPRAndTriageBarAbsenceOnMac() {
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-PRHubPaired"]
        app.launch()

        let firstCard = app.buttons.matching(
            NSPredicate(format: "label CONTAINS[c] %@", "Rate-limit the password reset endpoint")
        ).firstMatch
        XCTAssertTrue(firstCard.waitForExistence(timeout: 30), "first sample PR card in queue")
        app.activate()

        let toggle = app.buttons["pr-handedness-toggle"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), "toolbar handedness toggle")
        XCTAssertEqual(toggle.label, "Right")

        // Switch to Left-handed from the toolbar and open the first PR in SLA order (acme/api#88).
        toggle.click()
        XCTAssertEqual(toggle.label, "Left")
        firstCard.click()

        assertThumbTriageBarAbsentAndActionsReachable()
        XCTAssertTrue(staticText(containing: "acme/api#88").waitForExistence(timeout: 5), "first PR opened")

        // Advance to acme/mobile#57 via the toolbar Next PR button.
        app.buttons["pr-next"].firstMatch.click()
        XCTAssertTrue(
            staticText(containing: "acme/mobile#57").waitForExistence(timeout: 10),
            "toolbar Next PR advances to the second PR in the queue"
        )

        // Advance to acme/web#412 via Pull Request → Next PR (⌘]).
        XCTAssertTrue(app.menuBars.menuBarItems["Pull Request"].exists, "Pull Request menu present on macOS")
        app.typeKey("]", modifierFlags: .command)
        XCTAssertTrue(
            staticText(containing: "acme/web#412").waitForExistence(timeout: 10),
            "Cmd-] shortcut advances to the third PR in the queue"
        )

        // Open the diff and confirm the Files | Key lines panel sits on the leading (left) side in Left-handed mode.
        app.buttons["pr-review-changes"].firstMatch.click()
        let panel = element("diff-panel")
        let table = app.tables.firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 15), "diff panel opens")
        XCTAssertTrue(table.waitForExistence(timeout: 10), "diff table appears")
        XCTAssertLessThanOrEqual(
            panel.frame.maxX,
            table.frame.minX + 2,
            "left-handed places Files | Key lines panel (\(panel.frame)) to the left of the diff (\(table.frame))"
        )

        // Flip back to Right-handed using View → Switch Handedness (⇧⌘H) and confirm the panel moves to the right.
        app.typeKey("h", modifierFlags: [.command, .shift])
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
