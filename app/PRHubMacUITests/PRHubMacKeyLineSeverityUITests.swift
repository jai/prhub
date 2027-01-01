import XCTest

/// Summary proof and tests cards, then a decision note with Fix and Alternative, on the Mac. The checkout sample
/// carries severity, suggestedFix, alternative, proof and tests; on main these elements don't exist.
@MainActor
final class PRHubMacKeyLineSeverityUITests: PRHubMacUITestCase {
    private let decisionLine = "src/checkout/payments.ts:RIGHT:12"

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    private func picture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testSeverityProofTestsFixAndAlternativeOnMac() {
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-PRHubPaired"]
        app.launch()
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Show a retry button when checkout fails"))
            .firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 30), "the sample PR's card")
        app.activate()
        card.click()

        let review = app.buttons["pr-review-changes"].firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 15), "the PR's page")
        review.click()

        // Summary: proof and tests sections (by identifier, then assert label or value)
        let summary = element("key-lines-summary")
        XCTAssertTrue(summary.waitForExistence(timeout: 15), "the summary card")
        let proof = element("key-lines-summary-proof")
        let tests = element("key-lines-summary-tests")
        XCTAssertTrue(proof.exists, "proof section")
        XCTAssertTrue(tests.exists, "tests section")
        let proofText = proof.label.isEmpty ? (proof.value as? String ?? "") : proof.label
        let testsText = tests.label.isEmpty ? (tests.value as? String ?? "") : tests.label
        XCTAssertTrue(proofText.contains("Proof"), "proof text: \(proofText)")
        XCTAssertTrue(testsText.contains("Tests"), "tests text: \(testsText)")
        picture("mac-summary-proof-tests")

        // Decision line note: fix and alternative
        let row = element("key-line-\(decisionLine)")
        XCTAssertTrue(row.waitForExistence(timeout: 15), "the decision key line row")
        row.click()

        let fix = element("key-line-note-fix")
        XCTAssertTrue(fix.waitForExistence(timeout: 10), "the suggested fix section")
        let alt = element("key-line-note-alternative")
        XCTAssertTrue(alt.waitForExistence(timeout: 10), "the alternative section")
        picture("mac-key-line-fix-alt")
    }
}
