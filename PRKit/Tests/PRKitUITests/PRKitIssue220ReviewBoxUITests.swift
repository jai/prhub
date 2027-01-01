import XCTest

/// jai/prhub#220: Approve under the diff on an iPhone Duo, in dark mode and with a third-party keyboard, raised a box as
/// tall as all the room above the keyboard: the note's field in its middle and the diff gone behind it. Each review box
/// under the diff sits on the keyboard, only as tall as its words, with the diff above it.
@MainActor
final class PRKitIssue220ReviewBoxUITests: PRHubUITestCase {
    private static let reviews = ["pr-review-approve", "pr-review-request-changes", "pr-review-comment"]

    func testIssue220ReviewBoxesUnderTheDiffSitOnTheKeyboard() {
        openDiff(appearance: .dark)
        for review in Self.reviews {
            open(review)
            checkBoxSitsOnTheKeyboard(review)
            close(review)
        }
    }

    /// A third-party keyboard can come up in more than one step, each with its own height. Another keyboard of the
    /// Simulator's own, with a height of its own, is the nearest a test can come: the box follows it down and up.
    func testIssue220ReviewBoxFollowsTheKeyboardAsItChangesHeight() throws {
        openDiff(appearance: .light)
        open("pr-review-approve")
        checkBoxSitsOnTheKeyboard("approve")
        let keyboard = app.keyboards.firstMatch
        let before = keyboard.frame
        let other = otherKeyboardKey(in: keyboard)
        try XCTSkipUnless(other.exists, "The Simulator has one keyboard only")
        other.tap()
        XCTAssertTrue(waitFor { keyboard.frame != before }, "The other keyboard is another height")
        checkBoxSitsOnTheKeyboard("approve-other-keyboard")
        // Back to the letters, for the tests after this one.
        let back = otherKeyboardKey(in: keyboard)
        if back.exists {
            back.tap()
            _ = waitFor { keyboard.frame == before }
        }
        close("approve")
    }

    private func openDiff(appearance: XCUIDevice.Appearance) {
        XCUIDevice.shared.orientation = .portrait
        app.launch(["-PRHubPaired", "-prhubAlertsDeclined", "YES"], appearance: appearance)
        app.openPR("Show a retry button when checkout fails")
        let diff = app.buttons["pr-files-changed"]
        XCTAssertTrue(app.reveal(diff))
        diff.tap()
        XCTAssertTrue(app.buttons["file-header-0"].waitForExistence(timeout: 10))
    }

    private func open(_ review: String) {
        let button = app.buttons[review]
        XCTAssertTrue(button.waitForExistence(timeout: 10), review)
        XCTAssertTrue(waitFor { button.isHittable }, "\(review) is in the bar under the diff")
        app.waitForStill(button)
        button.tap()
    }

    private func close(_ review: String) {
        app.buttons["Cancel"].tap()
        XCTAssertTrue(waitFor { !self.app.keyboards.firstMatch.exists }, "\(review): Cancel lowers the keyboard")
    }

    private func otherKeyboardKey(in keyboard: XCUIElement) -> XCUIElement {
        let next = keyboard.buttons["Next keyboard"]
        return next.exists ? next : keyboard.buttons["Emoji"]
    }

    private func checkBoxSitsOnTheKeyboard(_ name: String) {
        let field = app.descendants(matching: .any)["inline-composer-field"].firstMatch
        let send = app.buttons["inline-composer-send"]
        let cancel = app.buttons["Cancel"]
        let keyboard = app.keyboards.firstMatch
        let header = app.buttons["file-header-0"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), name)
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), name)
        app.waitForStill(keyboard)
        app.waitForStill(send)
        recordScreenshot("issue220-\(name)")
        let top = keyboard.frame.minY
        let buttons = max(send.frame.maxY, cancel.frame.maxY)
        print("Issue 220 \(name): field \(field.frame), Send \(send.frame), Cancel \(cancel.frame), " +
            "keyboard \(keyboard.frame)")
        XCTAssertLessThanOrEqual(buttons, top, "\(name): Send and Cancel are above the keyboard")
        // The strip's padding under the buttons, and the keyboard's suggestions bar, which its frame leaves out: 50 pt on
        // an iPhone 17 Pro Max and 61 pt on an iPad Air with the fix, over 150 pt with main's box.
        XCTAssertLessThanOrEqual(top - buttons, 96, "\(name): the box sits on the keyboard")
        // One empty line, the buttons and the Request changes heading: a short box, not the room above the keyboard.
        XCTAssertLessThanOrEqual(top - field.frame.minY, 180, "\(name): the box is only as tall as its words")
        // On main the box covered the diff: its file's header was gone from the screen.
        XCTAssertTrue(header.exists && header.isHittable, "\(name): the diff is still there above the box")
        if header.exists {
            XCTAssertLessThanOrEqual(header.frame.maxY, field.frame.minY, "\(name): the diff's file is above the box")
        }
    }
}
