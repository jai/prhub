import Foundation
@testable import PRKit
import SwiftUI
import Testing

/// The new severity, suggestedFix, alternative, proof and tests UI drawn off screen, light and dark. Red first: on main
/// these properties don't exist, so the tests fail to compile; with the change they draw the new elements.
@MainActor
@Suite(.serialized)
struct PRKeyLineSeverityRenderingTests {
    private static let scale: CGFloat = 2

    private func pixel(_ points: CGFloat) -> Int {
        Int((points * Self.scale).rounded())
    }

    private func render(_ view: some View, width: CGFloat, in scheme: ColorScheme) throws -> Bitmap {
        let renderer = ImageRenderer(content: view.frame(width: width).environment(\.colorScheme, scheme))
        renderer.scale = Self.scale
        return try Bitmap(renderer.settledImage())
    }

    // MARK: - Severity chip on the row

    private static func rowWith(severity: String?) -> PRKeyLineRow {
        PRKeyLineRow(
            item: PRKeyLines.Item(
                path: "src/checkout/CheckoutError.tsx", line: 9, side: "RIGHT", kind: "risk",
                why: "If retryPayment throws, retrying stays true and the button stays disabled.",
                severity: severity, suggestedFix: "Wrap retryPayment in a try-catch and reset retrying on failure."
            ),
            isSelected: false, isReviewed: false, show: {}, explain: {}, setReviewed: { _ in }
        )
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func aRowWithSeverityDiffersFromOneWithout(_ scheme: ColorScheme) throws {
        let without = try render(Self.rowWith(severity: nil), width: 340, in: scheme)
        let with = try render(Self.rowWith(severity: "blocker"), width: 340, in: scheme)
        try Attachment.record(with.png(), named: "key-line-row-severity-\(scheme).png")
        #expect(with.width == without.width, "same card width")
        let differ = with.bytes != without.bytes
        #expect(differ, "the severity chip changes the row's pixels")
    }

    @Test func severityTitleMapsEachValue() {
        let items: [(String, String)] = [
            ("blocker", "Blocker"), ("should_fix", "Should fix"), ("nit", "Nit"), ("by_design", "By design"),
        ]
        for (value, expected) in items {
            let item = PRKeyLines.Item(
                path: "a.ts", line: 1, side: "RIGHT", kind: "risk", why: "test", severity: value
            )
            #expect(item.severityTitle == expected, "\(value) → \(expected)")
        }
        let none = PRKeyLines.Item(path: "a.ts", line: 1, side: "RIGHT", kind: "risk", why: "test")
        #expect(none.severityTitle == nil, "nil severity → nil title")
    }

    // MARK: - Proof and tests in the summary card

    @Test(arguments: [ColorScheme.light, .dark])
    func theSummaryCardShowsProofAndTests(_ scheme: ColorScheme) throws {
        let withProof = try summaryWith(proof: true, tests: "real")
        let without = try summaryWith(proof: nil, tests: nil)

        let cardWith = PRKeyLinesSummaryCard(summary: withProof, showBug: { _ in })
            .background(Color.groundCard)
        let cardNone = PRKeyLinesSummaryCard(summary: without, showBug: { _ in })
            .background(Color.groundCard)

        let richBitmap = try render(cardWith, width: 380, in: scheme)
        let plainBitmap = try render(cardNone, width: 380, in: scheme)
        try Attachment.record(richBitmap.png(), named: "key-lines-summary-proof-tests-\(scheme).png")
        #expect(richBitmap.height > plainBitmap.height, "proof and tests sections add height to the summary card")
    }

    @Test func qualityTitleMapsEachValue() {
        for (quality, expected) in [
            ("real", "Tests exercise the change"), ("mirror", "Tests mirror the implementation"),
            ("missing", "Tests missing"), ("not_applicable", "Tests not applicable"),
        ] {
            let testQuality = PRKeyLines.Summary.TestQuality(quality: quality, evidence: "x")
            #expect(testQuality.title == expected, "\(quality) → \(expected)")
        }
    }

    // MARK: - Decode tests

    @Test func aV5AnswerWithoutNewFieldsDecodesCleanly() throws {
        let json = """
        {"path": "src/a.ts", "line": 9, "side": "RIGHT", "kind": "risk",
         "why": "May throw and hang."}
        """
        let item = try JSONDecoder().decode(PRKeyLines.Item.self, from: Data(json.utf8))
        #expect(item.severity == nil)
        #expect(item.suggestedFix == nil)
        #expect(item.alternative == nil)
        #expect(item.alternativeWhy == nil)
    }

    @Test func aNewAnswerWithAllFieldsDecodes() throws {
        let json = """
        {"path": "src/a.ts", "line": 9, "side": "RIGHT", "kind": "decision",
         "why": "Uses polling instead of WebSocket.",
         "severity": "should_fix", "suggestedFix": "Switch to WebSocket.",
         "alternative": "WebSocket", "alternativeWhy": "Simpler to debug."}
        """
        let item = try JSONDecoder().decode(PRKeyLines.Item.self, from: Data(json.utf8))
        #expect(item.severity == "should_fix")
        #expect(item.suggestedFix == "Switch to WebSocket.")
        #expect(item.alternative == "WebSocket")
        #expect(item.alternativeWhy == "Simpler to debug.")
    }

    @Test func anUnknownSeverityDecodesAsIs() throws {
        let json = """
        {"path": "src/a.ts", "line": 9, "side": "RIGHT", "kind": "risk",
         "why": "Test.", "severity": "critical"}
        """
        let item = try JSONDecoder().decode(PRKeyLines.Item.self, from: Data(json.utf8))
        #expect(item.severity == "critical")
        #expect(item.severityTitle == nil, "unknown severity has no display title")
    }

    @Test func aSummaryWithoutProofAndTestsDecodes() throws {
        let json = """
        {"risk": "low", "riskWhy": "Small.", "points": ["One"], "bugs": []}
        """
        let summary = try JSONDecoder().decode(PRKeyLines.Summary.self, from: Data(json.utf8))
        #expect(summary.proof == nil)
        #expect(summary.tests == nil)
    }

    @Test func aSummaryWithProofAndTestsDecodes() throws {
        let json = """
        {"risk": "low", "riskWhy": "Small.", "points": ["One"], "bugs": [],
         "proof": {"holds": true, "evidence": "Matches."},
         "tests": {"quality": "real", "evidence": "Exercises the change."}}
        """
        let summary = try JSONDecoder().decode(PRKeyLines.Summary.self, from: Data(json.utf8))
        #expect(summary.proof?.holds == true)
        #expect(summary.proof?.evidence == "Matches.")
        #expect(summary.tests?.quality == "real")
    }

    // MARK: - Helpers

    private func summaryWith(proof: Bool?, tests: String?) throws -> PRKeyLines.Summary {
        var json = """
        {"risk": "medium", "riskWhy": "A retry can pay twice.",
         "points": ["Adds a Retry button"], "bugs": []
        """
        if let proof {
            json += #", "proof": {"holds": \#(proof), "evidence": "The diff adds a try-catch around retryPayment."}"#
        }
        if let tests {
            json += #", "tests": {"quality": "\#(tests)", "evidence": "Tests call retryPayment and assert the button state."}"#
        }
        json += "}"
        return try JSONDecoder().decode(PRKeyLines.Summary.self, from: Data(json.utf8))
    }
}
