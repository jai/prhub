import XCTest

/// The key lines strip and the key lines' marks in the diff (DESIGN.md, A key line; design run frame 5). Each key line
/// is marked, not only the one being looked at. The strip pins over the file header with one pill per key line: a tap
/// on a pill shows that line with its note, and a tick on the note shows in the pill and in the count. With the bars
/// shown or hidden the strip sits on top and the pinned file header sits right under it. What the pills and marks say
/// is `PRKeyLineMarksTests`'; this is what needs the app: the table's pinned header, the bars, and VoiceOver's view.
@MainActor
final class PRKitKeyLinesStripUITests: PRHubUITestCase {
    private static let checkout = "Show a retry button when checkout fails"
    private static let risk = "src/checkout/CheckoutError.tsx:RIGHT:9"
    private static let decision = "src/checkout/payments.ts:RIGHT:12"
    private static let logs = "Let the deploy team read staging logs"
    private static let foot = "zero-trust/log_readers.tf:RIGHT:143"

    override func setUpUI() {
        XCUIDevice.shared.orientation = .portrait
    }

    func testEveryKeyLineHasAPillThatShowsItAndCountsItsTick() {
        app.launch(["-PRHubPaired", "-prhubAlertsDeclined", "YES"], appearance: .light)
        app.openPR(Self.checkout)
        let files = app.buttons["pr-files-changed"]
        XCTAssertTrue(app.reveal(files), "Files changed on the PR's page")
        files.tap()

        let strip = app.descendants(matching: .any)["key-lines-strip"].firstMatch
        XCTAssertTrue(strip.waitForExistence(timeout: 10), "the key lines strip over the diff")
        let first = app.buttons["key-lines-strip-\(Self.risk)"]
        let second = app.buttons["key-lines-strip-\(Self.decision)"]
        XCTAssertTrue(first.exists && second.exists, "a pill for each key line")
        XCTAssertEqual(first.label, "Key line 1 of 2, CheckoutError.tsx line 9, Risk")
        XCTAssertEqual(second.label, "Key line 2 of 2, payments.ts line 12, Decision")
        XCTAssertEqual(first.value as? String, "not reviewed")
        let count = app.staticTexts["key-lines-strip-reviewed"]
        XCTAssertEqual(count.label, "0 of 2 reviewed")
        let marked = app.cells.matching(NSPredicate(format: "value BEGINSWITH 'key line'"))
        XCTAssertGreaterThanOrEqual(marked.count, 1, "each key line on screen is marked before any is picked")
        assertHeaderUnder(strip, "the pinned file header sits under the strip")
        keep("key-lines-strip-light-bars-shown")

        second.tap()
        let note = app.descendants(matching: .any)["key-line-note"].firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 5), "the pill shows its line's note")
        XCTAssertTrue(waitFor { second.isSelected }, "its pill is the selected one")
        let selected = app.cells.matching(NSPredicate(format: "value == 'key line, selected'")).firstMatch
        XCTAssertTrue(selected.waitForExistence(timeout: 5), "VoiceOver hears the line as the key line looked at")
        XCTAssertGreaterThanOrEqual(selected.frame.minY, strip.frame.maxY - 1, "the line is not under the strip")

        let reviewed = app.buttons["key-line-note-reviewed"].firstMatch
        app.waitForStill(reviewed)
        reviewed.tap()
        XCTAssertTrue(waitFor { second.value as? String == "reviewed" }, "the note's tick shows in its pill")
        XCTAssertTrue(waitFor { count.label == "1 of 2 reviewed" }, "and in the count")
        keep("key-lines-strip-light-picked-reviewed")
    }

    /// In the largest text a phone's diff keeps its room for the code: the strip steps aside, and the stepper still
    /// goes to each key line (PRKeyLinesStrip.isShown). An iPad keeps the strip.
    func testInTheLargestTextAPhoneLeavesTheStripOutAndAnIPadKeepsIt() {
        app.launch(
            ["-PRHubPaired", "-prhubAlertsDeclined", "YES",
             "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"],
            appearance: .light
        )
        app.openPR(Self.checkout)
        let files = app.buttons["pr-files-changed"]
        XCTAssertTrue(app.reveal(files), "Files changed on the PR's page")
        files.tap()
        let next = app.buttons["key-line-next"]
        XCTAssertTrue(next.waitForExistence(timeout: 10), "the stepper reaches the key lines")
        let strip = app.descendants(matching: .any)["key-lines-strip"].firstMatch
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCTAssertTrue(strip.waitForExistence(timeout: 5), "an iPad keeps the strip in the largest text")
        } else {
            XCTAssertFalse(strip.exists, "a phone leaves the strip out in the largest text")
            next.tap()
            let note = app.descendants(matching: .any)["key-line-note"].firstMatch
            XCTAssertTrue(note.waitForExistence(timeout: 5), "the stepper shows a key line's note")
        }
        keep("key-lines-strip-largest-text")
    }

    /// The status bar's tap takes the diff back to its top with the strip shown. UIKit scrolls nothing when two
    /// scroll views ask for the tap, and the strip's pills scroll sideways: the table is the one that asks.
    func testAStatusBarTapScrollsTheDiffToItsTopWithTheStripShown() throws {
        app.launch(["-PRHubPaired", "-PRHubLongDiff"], appearance: .light)
        let row = app.staticTexts[Self.logs]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let files = app.buttons["pr-files-changed"]
        XCTAssertTrue(files.waitForExistence(timeout: 5))
        files.tap()
        let strip = app.descendants(matching: .any)["key-lines-strip"].firstMatch
        XCTAssertTrue(strip.waitForExistence(timeout: 10), "the key lines strip over the diff")
        let lines = app.cells.matching(NSPredicate(format: "identifier BEGINSWITH 'diff-line-'"))
        XCTAssertTrue(lines.firstMatch.waitForExistence(timeout: 5), "the diff's lines")
        app.waitForStill(strip)
        let top = lines.allElementsBoundByIndex.filter(\.isHittable).min { $0.frame.minY < $1.frame.minY }
        let first = try app.cells[XCTUnwrap(top?.identifier, "the diff's top line on screen")]
        let table = app.tables.firstMatch
        for _ in 0 ..< 3 {
            table.swipeUp(velocity: .fast)
        }
        app.waitForStill(strip)
        XCTAssertFalse(first.exists && first.isHittable, "scrolled down, past the first line")
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
            .withOffset(CGVector(dx: 0, dy: 12)).tap()
        XCTAssertTrue(waitFor { first.exists && first.isHittable }, "the status bar's tap scrolls the diff to its top")
        XCTAssertTrue(strip.exists, "with the strip still shown")
        keep("key-lines-strip-status-bar-top")
    }

    func testTheStripStaysOnTopOfThePinnedHeaderWithTheBarsShownAndHiddenInLight() {
        checkStacking(.light)
    }

    func testTheStripStaysOnTopOfThePinnedHeaderWithTheBarsShownAndHiddenInDark() {
        checkStacking(.dark)
    }

    private func checkStacking(_ appearance: XCUIDevice.Appearance) {
        let mode = appearance == .dark ? "dark" : "light"
        app.launch(["-PRHubPaired", "-PRHubLongDiff"], appearance: appearance)
        let row = app.staticTexts[Self.logs]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let files = app.buttons["pr-files-changed"]
        XCTAssertTrue(files.waitForExistence(timeout: 5))
        files.tap()
        let strip = app.descendants(matching: .any)["key-lines-strip"].firstMatch
        XCTAssertTrue(strip.waitForExistence(timeout: 10), "the key lines strip over the diff")
        waitForBars(shown: true, "the diff opens with its bars")
        app.waitForStill(strip)
        assertHeaderUnder(strip, "bars shown: the header sits under the strip")
        keep("key-lines-strip-\(mode)-bars-shown")

        app.tables.firstMatch.swipeUp(velocity: .slow)
        waitForBars(shown: false, "scrolling down the code hides the bars")
        app.waitForStill(strip)
        let screen = app.windows.firstMatch.frame
        XCTAssertGreaterThan(strip.frame.minY, screen.minY, "the strip's pills stay below the clock")
        XCTAssertLessThan(strip.frame.minY, screen.minY + 80, "with the bars gone the strip moves up to the clock")
        assertHeaderUnder(strip, "bars hidden: the pinned header sits under the strip")
        keep("key-lines-strip-\(mode)-bars-hidden")

        let foot = app.buttons["key-lines-strip-\(Self.foot)"]
        XCTAssertTrue(foot.exists, "the last key line's pill")
        foot.tap()
        let selected = app.cells.matching(NSPredicate(format: "value == 'key line, selected'")).firstMatch
        XCTAssertTrue(selected.waitForExistence(timeout: 5), "the pill jumps down the file to its line")
        app.waitForStill(selected)
        XCTAssertTrue(selected.isHittable)
        XCTAssertGreaterThanOrEqual(selected.frame.minY, strip.frame.maxY - 1, "the line is not under the strip")
        keep("key-lines-strip-\(mode)-jumped")
    }

    /// The topmost file header on screen, the pinned one, starts where the strip ends.
    private func assertHeaderUnder(_ strip: XCUIElement, _ message: String) {
        let headers = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'file-header-'"))
        let pinned = headers.allElementsBoundByIndex.filter(\.isHittable).min { $0.frame.minY < $1.frame.minY }
        guard let pinned else {
            return XCTFail("no file header on screen")
        }
        XCTAssertEqual(pinned.frame.minY, strip.frame.maxY, accuracy: 1.5, message)
    }

    /// The bars leave and come back together: the Settings tab stands for both.
    private func waitForBars(shown: Bool, _ message: String) {
        let settings = app.tab(.settings)
        XCTAssertTrue(waitFor { (settings.exists && settings.isHittable) == shown }, message)
    }

    private func keep(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        attachment.name = "\(name)-\(device)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
