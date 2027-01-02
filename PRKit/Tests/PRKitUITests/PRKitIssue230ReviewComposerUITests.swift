import notify
import XCTest

/// The review box on a PR's page, frame by frame (jai/prhub#230). A test that waits for the page to be still sees only
/// where things end. On an iPad the box opened, closed and opened again, and the keyboard stayed up over the page after
/// the box had gone and came back up after the review was sent. These tests read the app's own count of keyboard shows
/// and hides, and how long the keyboard stayed with no box open (`PRInputProbe`, `pr-fixture-input`). They also check
/// that the review's toast covers none of the PR's title.
@MainActor
final class PRKitIssue230ReviewComposerUITests: PRHubUITestCase {
    private let checkout = "Show a retry button when checkout fails"
    private let reviewResponse = "app.prhub.tests.review.\(UUID().uuidString)"
    /// The longest the keyboard may stay up with no box open: a close drops it at once, well inside one fold.
    private let strayLimit = 100

    /// One tap opens the box and raises the keyboard once. Cancel drops it once, at once, and it stays down.
    func testIssue230OpenAndCancelRaiseAndDropTheKeyboardOnce() {
        launch()
        let approve = openCheckout()
        approve.tap()
        waitForBox()
        assertInput(shows: 1, hides: 0, "the open")

        app.buttons["Cancel"].firstMatch.tap()
        waitForClose()
        assertInput(shows: 1, hides: 1, "the close")

        approve.tap()
        waitForBox()
        assertInput(shows: 2, hides: 1, "the second open")
    }

    /// A second tap on the bar's button is not a close: the box stays open with its words. Like any tap on the page,
    /// it may put the keyboard away, once; it never brings it back up.
    func testIssue230ASecondTapOnTheBarKeepsTheBoxOpen() {
        launch()
        let approve = openCheckout()
        approve.tap()
        waitForBox()
        approve.tap()
        settle()
        XCTAssertTrue(app.buttons["inline-composer-send"].exists, "the box is still open")
        assertInput(shows: 1, hides: nil, "the second tap")
    }

    /// Send closes the box and drops the keyboard once. It does not come back while the review goes.
    func testIssue230SendDropsTheKeyboardOnce() {
        launch(holdingTheReview: true)
        let approve = openCheckout()
        approve.tap()
        waitForBox()
        app.buttons["inline-composer-send"].firstMatch.tap()
        waitForClose()
        assertInput(shows: 1, hides: 1, "the send")
        releaseReview()
    }

    /// The review's toast is in its own place at the top: the PR's title moves down under it, so the toast covers
    /// none of the title. It is checked while the review goes and again once it is approved.
    func testIssue230TheToastCoversNoneOfTheTitle() {
        launch(holdingTheReview: true)
        let approve = openCheckout()
        approve.tap()
        waitForBox()
        app.buttons["inline-composer-send"].firstMatch.tap()
        let toast = app.descendants(matching: .any)["pr-review-toast"].firstMatch
        let words = app.descendants(matching: .any)["pr-review-toast-words"].firstMatch
        XCTAssertTrue(toast.waitForExistence(timeout: 5))
        let title = app.descendants(matching: .any)["pr-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        app.waitForStill(toast)
        app.waitForStill(title)
        recordScreenshot("issue-230-toast-sending")
        XCTAssertFalse(toast.frame.intersects(title.frame), "sending: toast \(toast.frame), title \(title.frame)")
        releaseReview()
        XCTAssertTrue(waitFor(timeout: 20) { words.label == "Approved" })
        app.waitForStill(title)
        XCTAssertFalse(toast.frame.intersects(title.frame), "approved: toast \(toast.frame), title \(title.frame)")
    }

    // MARK: - Helpers

    /// The app's count of keyboard shows and hides since the page was still (launching and opening the PR can show
    /// or hide a keyboard of their own), and that the keyboard was never up with no box open: not shown then, not
    /// left up after a close for longer than `strayLimit`, and not up now.
    private func assertInput(shows: Int, hides: Int?, _ step: String, line: UInt = #line) {
        let (values, label) = readProbe(line: line)
        let change = { (key: String) in (values[key] ?? -1000) - (self.baseline[key] ?? 0) }
        let seen = "\(step): \(label), from \(baselineLabel)"
        XCTAssertEqual(change("shows"), shows, "keyboard shows, \(seen)", line: line)
        if let hides {
            XCTAssertEqual(change("hides"), hides, "keyboard hides, \(seen)", line: line)
        } else {
            XCTAssertLessThanOrEqual(change("hides"), 1, "keyboard hides, \(seen)", line: line)
        }
        XCTAssertEqual(change("strayShows"), 0, "keyboard shown with no box open, \(seen)", line: line)
        XCTAssertEqual(values["strayNow"], 0, "keyboard up now with no box open, \(seen)", line: line)
        XCTAssertLessThan(change("strayMs"), strayLimit, "keyboard left up after the box closed, \(seen)", line: line)
    }

    private var baseline: [String: Int] = [:]
    private var baselineLabel = ""

    private func readProbe(line: UInt = #line) -> ([String: Int], String) {
        let element = app.descendants(matching: .any)["pr-fixture-input"].firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: 5), "the fixture's input probe", line: line)
        let label = element.label
        var values: [String: Int] = [:]
        for pair in label.split(separator: " ") {
            let parts = pair.split(separator: "=")
            if parts.count == 2, let value = Int(parts[1]) {
                values[String(parts[0])] = value
            }
        }
        return (values, label)
    }

    private func launch(holdingTheReview: Bool = false) {
        if holdingTheReview {
            app.launchEnvironment["PRHubReviewResponse"] = reviewResponse
        }
        app.launch(["-PRHubPaired", "-prhubAlertsDeclined", "YES", "-PRHubCountInput"], appearance: .dark)
    }

    private func releaseReview() {
        XCTAssertEqual(notify_post(reviewResponse), UInt32(NOTIFY_STATUS_OK))
    }

    /// The PR's page, still, with its Approve button in reach.
    private func openCheckout() -> XCUIElement {
        app.openPR(checkout)
        let approve = app.buttons["pr-review-approve"].firstMatch
        XCTAssertTrue(approve.waitForExistence(timeout: 10))
        XCTAssertTrue(app.reveal(approve))
        app.waitForStill(approve)
        settle()
        (baseline, baselineLabel) = readProbe()
        XCTAssertEqual(baseline["strayNow"], 0, "no keyboard on the still page: \(baselineLabel)")
        return approve
    }

    private func waitForBox() {
        XCTAssertTrue(app.buttons["inline-composer-send"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        settle()
    }

    private func waitForClose() {
        XCTAssertTrue(app.buttons["inline-composer-send"].firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        settle()
    }

    /// Two seconds: long enough for a keyboard that comes back after a close (about half a second on the iPad).
    private func settle() {
        RunLoop.current.run(until: Date.now.addingTimeInterval(2))
    }
}
