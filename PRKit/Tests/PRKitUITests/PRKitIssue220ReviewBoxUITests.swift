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

    /// A review longer than the room under the diff grows the field to its limit and scrolls inside it, with Send and
    /// Cancel still on the keyboard (what `testIssue200LargeTextInLandscapeDiff` checks on an iPad, in portrait here).
    func testIssue220ALongReviewUnderTheDiffKeepsItsButtons() {
        openDiff(appearance: .light)
        open("pr-review-request-changes")
        let field = app.descendants(matching: .any)["inline-composer-field"].firstMatch
        let send = app.buttons["inline-composer-send"]
        let cancel = app.buttons["Cancel"]
        let keyboard = app.keyboards.firstMatch
        let heading = app.staticTexts["pr-request-changes-heading"].firstMatch
        let header = app.buttons["file-header-0"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        app.waitForStill(send)
        let empty = field.frame.height
        let draft = (["First review line"] + (2 ... 15).map { "\($0)" } + ["Last review line"]).joined(separator: "\n")
        UIPasteboard.general.string = draft
        defer { UIPasteboard.general.string = nil }
        field.press(forDuration: 0.8)
        let paste = app.menuItems["Paste"].firstMatch
        let pasteButton = app.buttons["Paste"].firstMatch
        XCTAssertTrue(waitFor { paste.exists || pasteButton.exists }, "The edit menu offers Paste")
        (paste.exists ? paste : pasteButton).tap()
        XCTAssertTrue(waitFor { field.value as? String == draft })
        app.waitForStill(send)
        recordScreenshot("issue220-long-review")
        print("Issue 220 long review: field \(field.frame) from \(empty) high, heading \(heading.frame), " +
            "diff header \(header.frame), Send \(send.frame), Cancel \(cancel.frame), keyboard \(keyboard.frame)")
        XCTAssertGreaterThan(field.frame.height, empty, "The field grows with the review")
        // A box that runs over its limit keeps its bottom and pushes its top up over the diff.
        XCTAssertGreaterThanOrEqual(field.frame.minY, heading.frame.maxY, "The field starts below the box's heading")
        XCTAssertTrue(header.exists && header.isHittable, "The diff is still there above the box")
        XCTAssertGreaterThanOrEqual(heading.frame.minY, header.frame.maxY, "The box's heading is below the diff's file")
        XCTAssertLessThanOrEqual(max(send.frame.maxY, cancel.frame.maxY), keyboard.frame.minY)
        XCTAssertTrue(send.isHittable && cancel.isHittable, "Send and Cancel stay tappable")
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
            "keyboard \(keyboard.frame), diff header shown \(header.exists)")
        XCTAssertLessThanOrEqual(buttons, top, "\(name): Send and Cancel are above the keyboard")
        // The strip's padding under the buttons, and the keyboard's suggestions bar, which its frame leaves out: 50 pt on
        // an iPhone 17 Pro Max and 61 pt on an iPad Air with the fix.
        XCTAssertLessThanOrEqual(top - buttons, 96, "\(name): the box sits on the keyboard")
        // One empty line, the buttons and the Request changes heading: a short box, not the room above the keyboard.
        XCTAssertLessThanOrEqual(top - field.frame.minY, 180, "\(name): the box is only as tall as its words")
        // On main the box covered the diff: its file's header was gone from the screen.
        XCTAssertTrue(header.exists && header.isHittable, "\(name): the diff is still there above the box")
        XCTAssertLessThanOrEqual(header.frame.maxY, field.frame.minY, "\(name): the diff's file is above the box")
    }
}
