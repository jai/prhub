import Foundation
@testable import PRKit
import SwiftUI
import Testing
#if os(iOS)
    import UIKit
#else
    import AppKit
#endif

/// A line too long for the diff is read whole, in the diff's width: it wraps, its last characters are drawn inside its
/// row, and nothing scrolls sideways (a teammate's feedback, 2026-11-25: a README's paragraph, a long comment and a
/// dashboard saved as one line were cut at 160 columns with nothing to show the rest). On a phone's width, at the
/// default text size and a large one; the Mac's table is checked the same way.
@MainActor
struct DiffLongLineTests {
    private nonisolated static let width: CGFloat = 402
    private nonisolated static let prose = "+" + String(repeating: "A panel turns red when one request in a hundred fails. ", count: 12)
        + "END-OF-PARAGRAPH"
    private nonisolated static let code = "+            guard number < RetryPolicy.maximumAttempts, failure.kind != .declined, "
        + "failure.kind != .cancelled, !failure.isPermanent, clock.now < deadline else { return nil } // END-OF-CALL"
    private nonisolated static let minified = "+" + String(repeating: #"{"id":1,"type":"timeseries"},"#, count: 30) + "END-OF-JSON"

    @Test(arguments: [prose, code, minified], [CGFloat(12), 20])
    func aLongLinesLastCharactersAreDrawnInItsRow(line: String, size: CGFloat) throws {
        let table = try LongLineTable(lines: [line], fontSize: size)
        let row = try table.row(0)
        #expect(row.text == DiffWrap.strippingLeadingIndent(String(line.dropFirst())), "the whole line, with no cut mark")
        #expect(row.text.hasSuffix(String(line.suffix(8))))
        #expect(row.labelFrame.maxX <= Self.width, "inside the screen's width")
        #expect(row.neededHeight <= row.labelFrame.height + 0.5, "every wrapped row of it is inside its row")
        #expect(row.neededHeight > table.metrics.rowHeight * 2, "the case this is for: it takes several rows")
        #expect(table.sidewaysRoom <= 0.5, "nothing to scroll sideways")
    }

    /// A wrapped line's numbers stay beside its first row, and a line that fits keeps the one fixed height.
    @Test func theNumbersStayBesideAWrappedLinesFirstRow() throws {
        let table = try LongLineTable(lines: [Self.prose, "+short"], fontSize: 12)
        let wrapped = try table.row(0)
        #expect(wrapped.numberFrame.height <= table.metrics.rowHeight)
        #expect(wrapped.numberIsAtTheTop)
        #expect(wrapped.height > table.metrics.rowHeight)
        #expect(try table.row(1).height == table.metrics.rowHeight)
    }

    /// Prose breaks between words: every wrapped row but the last ends at a space, never inside a word.
    @Test func proseWrapsBetweenWords() throws {
        let table = try LongLineTable(lines: [Self.prose], fontSize: 12)
        let wrap = try #require(table.container.wrap)
        let text = wrap.text(line: table.firstLine, piece: 0, of: table.container.document)
        let rows = Self.wrappedRows(of: text, width: wrap.width)
        #expect(rows.count > 3)
        for row in rows.dropLast() {
            #expect(row.hasSuffix(" ") || row.hasSuffix("-"), "\(row.suffix(12))")
        }
    }

    /// Minified code has no words to break between: every row but the last is full, the first from the line's `+`.
    @Test func minifiedCodeFillsEveryRow() throws {
        let table = try LongLineTable(lines: [Self.minified], fontSize: 12)
        let wrap = try #require(table.container.wrap)
        let text = wrap.text(line: table.firstLine, piece: 0, of: table.container.document)
        let rows = Self.wrappedRows(of: text, width: wrap.width)
        #expect(rows.count > 3)
        #expect(rows[0].hasPrefix("{") && rows[0].count >= wrap.columns - 1)
        #expect(Set(rows.dropFirst().dropLast().map(\.count)).count == 1, "each later row holds as much as the next")
    }

    /// A megabyte on one line opens as its first twenty rows with "Show full line" under them: no row holds the
    /// megabyte, so nothing lays it out at once, and the next file is a screen away.
    @Test func aMegabyteOnOneLineOpensAsItsFirstRows() throws {
        let line = "+" + String(repeating: #"{"id":1,"type":"timeseries","title":"Checkout requests"},"#, count: 19000)
        #expect(line.utf8.count > 1_000_000)
        let table = try LongLineTable(lines: [line], fontSize: 12)
        let rows = table.container.rows.files[0].rows
        #expect(rows == [.line(3), .line(table.firstLine), .rest(table.firstLine)], "the hunk, the start, the button")
        let start = try table.row(0)
        #expect(start.text.utf8.count <= DiffDocument.pieceBytes)
        let drawn = CGFloat(DiffWrap.shownRows) * table.metrics.code.diffLineHeight
        #expect(start.height == ceil(drawn) + DiffMetrics.rowPadding, "twenty rows of it")
        #expect(abs(start.neededHeight - drawn) <= 1, "the label draws those rows and no more, and they fill it")
    }

    /// With wrapping off the code scrolls sideways as it did, a long line cut with its mark.
    @Test func withWrappingOffALongLineScrollsSideways() throws {
        let table = try LongLineTable(lines: [Self.prose], fontSize: 12, wraps: false)
        let row = try table.row(0)
        #expect(row.text.hasSuffix("⋯"))
        #expect(row.height == table.metrics.rowHeight)
        #expect(table.sidewaysRoom > 0)
    }

    /// The text of each row `text` wraps to in `width`, as TextKit breaks it.
    private static func wrappedRows(of text: NSAttributedString, width: CGFloat) -> [String] {
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        var rows: [String] = []
        var glyph = 0
        while glyph < layout.numberOfGlyphs {
            var range = NSRange()
            layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &range)
            let characters = layout.characterRange(forGlyphRange: range, actualGlyphRange: nil)
            rows.append((text.string as NSString).substring(with: characters))
            glyph = NSMaxRange(range)
        }
        return rows
    }
}
