import XCTest

/// Verifies the key-line note's Reviewed toggle in place: tapping Reviewed updates VoiceOver state ("Reviewed",
/// "checked" <-> "not checked"), leaves every sub-element frame unchanged (nothing moves or resizes), and reverses
/// cleanly when tapped again.
@MainActor
final class PRKitKeyLineNoteReviewedUITests: PRHubUITestCase {
    private let line = "src/checkout/CheckoutError.tsx:RIGHT:9"

    @MainActor override func setUp() async throws {
        try await super.setUp()
        XCUIDevice.shared.orientation = .portrait
    }

    func testMarkingAndUnmarkingKeyLineNoteReviewedMovesNothingAndUpdatesVoiceOver() {
        app.launch(["-PRHubPaired", "-prhubAlertsDeclined", "YES"], appearance: .light)
        app.openPR("Show a retry button when checkout fails")
        let review = app.buttons["pr-review-changes"]
        XCTAssertTrue(app.reveal(review), "Review changes, on the PR's page")
        review.tap()
        let row = app.buttons["key-line-\(line)"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the panel open on Key lines")
        app.waitForStill(row)
        row.tap()

        let reviewed = app.buttons["key-line-note-reviewed"].firstMatch
        XCTAssertTrue(reviewed.waitForExistence(timeout: 5), "Reviewed button on the note")
        app.waitForStill(reviewed)

        let noteBody = app.descendants(matching: .any)["key-line-note"].firstMatch
        let explain = app.buttons["key-line-note-explain"].firstMatch
        let add = app.buttons["key-line-note-add"].firstMatch
        let copy = app.buttons["key-line-note-copy"].firstMatch
        let close = app.buttons["key-line-note-close"].firstMatch
        XCTAssertTrue(noteBody.exists && copy.exists && close.exists)

        let before = captureFrames(
            note: noteBody, reviewed: reviewed, explain: explain, add: add, copy: copy, close: close
        )
        XCTAssertEqual(reviewed.label, "Reviewed")
        XCTAssertEqual(reviewed.value as? String, "not checked")

        reviewed.tap()
        XCTAssertTrue(waitFor { reviewed.exists && reviewed.value as? String == "checked" }, "marks reviewed")
        app.waitForStill(reviewed)
        XCTAssertEqual(reviewed.label, "Reviewed", "VoiceOver label stays Reviewed")
        let afterMark = captureFrames(
            note: noteBody, reviewed: reviewed, explain: explain, add: add, copy: copy, close: close
        )
        assertSameFrames(before, afterMark, context: "after marking Reviewed")

        reviewed.tap()
        XCTAssertTrue(waitFor { reviewed.exists && reviewed.value as? String == "not checked" }, "un-marking reverses")
        app.waitForStill(reviewed)
        XCTAssertEqual(reviewed.label, "Reviewed", "VoiceOver label stays Reviewed after un-marking")
        let afterUnmark = captureFrames(
            note: noteBody, reviewed: reviewed, explain: explain, add: add, copy: copy, close: close
        )
        assertSameFrames(before, afterUnmark, context: "after un-marking Reviewed")
    }

    private func captureFrames(
        note: XCUIElement, reviewed: XCUIElement, explain: XCUIElement, add: XCUIElement,
        copy: XCUIElement, close: XCUIElement
    ) -> [String: CGRect] {
        var frames: [String: CGRect] = [
            "note": note.frame,
            "reviewed": reviewed.frame,
            "copy": copy.frame,
            "close": close.frame,
        ]
        if explain.exists {
            frames["explain"] = explain.frame
        }
        if add.exists {
            frames["add"] = add.frame
        }
        return frames
    }

    private func assertSameFrames(_ expected: [String: CGRect], _ actual: [String: CGRect], context: String) {
        XCTAssertEqual(Set(expected.keys), Set(actual.keys), "same visible controls \(context)")
        for (key, before) in expected {
            guard let after = actual[key] else { continue }
            XCTAssertEqual(before.minX, after.minX, accuracy: 0.5, "\(key).minX stayed put \(context)")
            XCTAssertEqual(before.minY, after.minY, accuracy: 0.5, "\(key).minY stayed put \(context)")
            XCTAssertEqual(before.width, after.width, accuracy: 0.5, "\(key).width stayed put \(context)")
            XCTAssertEqual(before.height, after.height, accuracy: 0.5, "\(key).height stayed put \(context)")
        }
    }
}
