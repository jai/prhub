import Foundation
@testable import PRKit
import PRKitCore
import SwiftUI
import Testing

/// Every key line is marked in the diff, not just the one being looked at: an orange number cell on each, "key line"
/// for VoiceOver, and a pill in the key lines strip that says where it is (DESIGN.md, A key line).
@MainActor
struct PRKeyLineMarksTests {
    private static let diff = """
    diff --git a/src/checkout/CheckoutError.tsx b/src/checkout/CheckoutError.tsx
    --- a/src/checkout/CheckoutError.tsx
    +++ b/src/checkout/CheckoutError.tsx
    @@ -1,4 +1,5 @@
     import { useState } from "react";
    +import { retryPayment } from "./payments";
     // Shown when the payment step fails.
    -  return <p>Payment failed.</p>;
    +  const [retrying, setRetrying] = useState(false);
     }
    diff --git a/src/checkout/payments.ts b/src/checkout/payments.ts
    --- a/src/checkout/payments.ts
    +++ b/src/checkout/payments.ts
    @@ -10,2 +10,3 @@
       return api.post(`/orders/${order.id}/pay`);
     }
    +// The server ignores a second payment for the same order.

    """

    private let document = DiffDocument(data: Data(Self.diff.utf8))
    private let added = PRKeyLines.Item(
        path: "src/checkout/CheckoutError.tsx", line: 2, side: "RIGHT", kind: "risk", why: "an import"
    )
    private let removed = PRKeyLines.Item(
        path: "src/checkout/CheckoutError.tsx", line: 3, side: "LEFT", kind: "logic", why: "the old words"
    )
    private let unchanged = PRKeyLines.Item(
        path: "src/checkout/CheckoutError.tsx", line: 3, side: "RIGHT", kind: "logic", why: "a comment"
    )
    private let other = PRKeyLines.Item(
        path: "src/checkout/payments.ts", line: 12, side: "RIGHT", kind: "decision", why: "the server's promise"
    )

    /// The document's line that `item` names, by its file and side.
    private func index(of item: PRKeyLines.Item) -> Int? {
        document.lines.indices.first { index in
            let line = document.lines[index]
            let number = item.side == "RIGHT" ? line.newLine : line.oldLine
            return line.kind != .file && line.kind != .hunk && line.kind != .meta
                && document.files[line.file] == item.path && number == item.line
        }
    }

    @Test func everyKeyLineIsMarkedNotOnlyTheOneWithItsNoteOpen() throws {
        let items = [added, removed, other]
        let rows = DiffRows(document: document, threads: [], note: other, keyLines: items)
        let marked = try items.map { try #require(index(of: $0)) }
        #expect(rows.keyLines == Set(marked))
        #expect(rows.noteLine == index(of: other))
    }

    @Test func aKeyLineCountsTheNumberOfItsOwnSide() throws {
        let rows = DiffRows(document: document, threads: [], keyLines: [removed])
        let line = try #require(index(of: removed))
        #expect(rows.keyLines == [line])
        #expect(document.lines[line].kind == .removed, "line 3 on the left is the removed one, not the comment")
    }

    @Test func changedLinesOnlyKeepsAnUnchangedKeyLine() throws {
        let plain = DiffRows(document: document, threads: [], changedLinesOnly: true)
        let kept = DiffRows(document: document, threads: [], changedLinesOnly: true, keyLines: [unchanged])
        let line = try #require(index(of: unchanged))
        let shown = { (rows: DiffRows) in rows.files.flatMap(\.rows).contains(.line(line)) }
        #expect(!shown(plain), "an unchanged line is left out")
        #expect(shown(kept), "unless it is a key line")
        #expect(kept.keyLines == [line])
    }

    @Test func aKeyLineTheDiffDoesNotShowMarksNothing() {
        let gone = PRKeyLines.Item(path: "src/elsewhere.ts", line: 4, side: "RIGHT", kind: "risk", why: "not here")
        #expect(DiffRows(document: document, threads: [], keyLines: [gone]).keyLines.isEmpty)
    }

    @Test func voiceOverHearsEachKeyLineAndTheSelectedOne() {
        #expect(DiffLineNames.value(isKeyLine: true, isSelected: false) == "key line")
        #expect(DiffLineNames.value(isKeyLine: true, isSelected: true) == "key line, selected")
        #expect(DiffLineNames.value(isKeyLine: false, isSelected: false) == nil)
    }

    @Test func aPillSaysItsSeverityAndItsKindWithoutOne() {
        #expect(PRKeyLinesStrip.tag(added, severity: "blocker") == "Blocker")
        #expect(PRKeyLinesStrip.tag(added, severity: "should_fix") == "Should fix")
        #expect(PRKeyLinesStrip.tag(removed, severity: "nit") == "Nit")
        #expect(PRKeyLinesStrip.tag(other, severity: "by_design") == "By design")
        #expect(PRKeyLinesStrip.tag(added, severity: nil) == "Risk", "none: its kind")
        #expect(PRKeyLinesStrip.tag(other, severity: "critical") == "Decision", "one this build doesn't know: its kind")
    }

    @Test func aPillsVoiceOverLabelSaysWhereItIsAndWhatItIs() {
        #expect(
            PRKeyLinesStrip.spokenLabel(added, place: 0, count: 2, severity: nil)
                == "Key line 1 of 2, CheckoutError.tsx line 2, Risk"
        )
        #expect(
            PRKeyLinesStrip.spokenLabel(removed, place: 1, count: 3, severity: "by_design")
                == "Key line 2 of 3, CheckoutError.tsx old line 3, Logic, by design"
        )
        #expect(
            PRKeyLinesStrip.spokenLabel(other, place: 2, count: 3, severity: "critical")
                == "Key line 3 of 3, payments.ts line 12, Decision"
        )
        #expect(PRKeyLinesStrip.reviewedWords(0, of: 2) == "0 of 2 reviewed")
    }

    @Test func theStripStepsAsideAtAnAccessibilityTextSizeWhereWidthOrHeightIsCompact() {
        let shown = PRKeyLinesStrip.isShown
        #expect(shown(.large, false, true), "a phone upright")
        #expect(shown(.xxxLarge, false, true), "the largest size before accessibility")
        #expect(shown(.large, true, false), "a big phone on its side, at a usual size")
        #expect(!shown(.accessibility1, false, true), "a phone upright at an accessibility size")
        #expect(!shown(.accessibility5, false, true))
        #expect(!shown(.accessibility1, false, false), "a phone on its side")
        #expect(!shown(.accessibility1, true, false), "a Plus or Pro Max on its side: regular width, compact height")
        #expect(shown(.accessibility5, true, true), "an iPad or the Mac keeps it")
    }
}
