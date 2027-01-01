import XCTest

/// The severity chip on a key line row, the suggested fix and alternative on the note, and the proof and tests cards on
/// the summary, on the checkout sample. Red first: on main these elements don't exist, so the assertions fail. One walk,
/// one launch per appearance.
@MainActor
final class PRKitKeyLineSeverityUITests: PRHubUITestCase {
    private let riskLine = "src/checkout/CheckoutError.tsx:RIGHT:9"
    private let decisionLine = "src/checkout/payments.ts:RIGHT:12"

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    // MARK: - Light walk

    func testSeverityProofTestsFixAndAlternativeInLight() {
        app.launch(["-PRHubPaired", "-prhubAlertsDeclined", "YES"], appearance: .light)
        app.openPR("Show a retry button when checkout fails")
        let review = app.buttons["pr-review-changes"]
        XCTAssertTrue(app.reveal(review), "Review changes")
        review.tap()

        // Summary card: proof and tests (by identifier, then assert their labels)
        let summary = element("key-lines-summary")
        XCTAssertTrue(summary.waitForExistence(timeout: 10), "the summary card")
        app.waitForStill(summary)
        let proof = element("key-lines-summary-proof")
        let tests = element("key-lines-summary-tests")
        XCTAssertTrue(proof.exists, "the proof section")
        XCTAssertTrue(tests.exists, "the tests section")
        XCTAssertTrue(proof.label.contains("Proof gaps"), "proof label: \(proof.label)")
        XCTAssertTrue(tests.label.contains("Tests missing"), "tests label: \(tests.label)")
        recordScreenshot("summary-proof-tests-light")

        // Key line row: severity chip via VoiceOver label
        let row = app.buttons["key-line-\(riskLine)"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the risk key line row")
        app.waitForStill(row)
        XCTAssertTrue(row.label.hasPrefix("Risk, Blocker,"), "severity in VoiceOver: \(row.label)")
        recordScreenshot("key-line-row-severity-light")

        // Key line note: suggestedFix + alternative on the decision line
        let decisionRow = app.buttons["key-line-\(decisionLine)"]
        XCTAssertTrue(decisionRow.waitForExistence(timeout: 10), "the decision key line row")
        app.waitForStill(decisionRow)
        XCTAssertTrue(app.reveal(decisionRow), "reveal decision row")
        decisionRow.tap()

        let fix = element("key-line-note-fix")
        XCTAssertTrue(fix.waitForExistence(timeout: 5), "the suggested fix section in the note")
        XCTAssertTrue(
            fix.label.hasPrefix("Suggested fix: Add an idempotency key"),
            "fix VoiceOver: \(fix.label)"
        )

        let alt = element("key-line-note-alternative")
        XCTAssertTrue(alt.waitForExistence(timeout: 5), "the alternative section in the note")
        XCTAssertTrue(
            alt.label.hasPrefix("Alternative: Use the Payments SDK built-in retry"),
            "alt VoiceOver: \(alt.label)"
        )
        recordScreenshot("key-line-note-fix-alt-light")
    }

    // MARK: - Dark walk

    func testSeverityProofTestsFixAndAlternativeInDark() {
        app.launch(["-PRHubPaired", "-prhubAlertsDeclined", "YES"], appearance: .dark)
        app.openPR("Show a retry button when checkout fails")
        let review = app.buttons["pr-review-changes"]
        XCTAssertTrue(app.reveal(review))
        review.tap()

        // Summary card: proof and tests (by identifier)
        let summary = element("key-lines-summary")
        XCTAssertTrue(summary.waitForExistence(timeout: 10))
        app.waitForStill(summary)
        XCTAssertTrue(element("key-lines-summary-proof").exists, "proof section")
        XCTAssertTrue(element("key-lines-summary-tests").exists, "tests section")
        recordScreenshot("summary-proof-tests-dark")

        // Key line row: severity chip
        let row = app.buttons["key-line-\(riskLine)"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        app.waitForStill(row)
        XCTAssertTrue(row.label.hasPrefix("Risk, Blocker,"), "severity in VoiceOver: \(row.label)")

        // Key line note: suggestedFix + alternative
        let decisionRow = app.buttons["key-line-\(decisionLine)"]
        XCTAssertTrue(decisionRow.waitForExistence(timeout: 10))
        app.waitForStill(decisionRow)
        XCTAssertTrue(app.reveal(decisionRow), "reveal decision row")
        decisionRow.tap()

        let fix = element("key-line-note-fix")
        XCTAssertTrue(fix.waitForExistence(timeout: 5), "suggested fix in dark")
        let alt = element("key-line-note-alternative")
        XCTAssertTrue(alt.waitForExistence(timeout: 5), "alternative in dark")
        recordScreenshot("key-line-note-fix-alt-dark")
    }
}
