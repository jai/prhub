import Foundation
@testable import PRKit
import Testing

struct DiffSelectionTests {
    @Test func issue197CopiesOnlySourceBetweenUTF16Offsets() throws {
        let document = DiffDocument(data: Data("""
        diff --git a/a b/a
        --- a/a
        +++ b/a
        @@ -1,2 +1,2 @@
        -  old 🐈
        +  new 🐈
          tail
        """.utf8))
        let rows = DiffRows(document: document, threads: [])
        let code = DiffSelectableText(document: document, rows: rows, visibleSections: [0])
        let old = try #require(code.ranges[IndexPath(item: 1, section: 0)])
        let tail = try #require(code.ranges[IndexPath(item: 3, section: 0)])
        #expect(code.string as String == "  old 🐈\n  new 🐈\n tail")
        #expect(code.rowIndex(at: old.location) == 0)
        #expect(code.rowIndex(at: tail.location) == 2)
        #expect(code.rowIndex(at: code.string.length + 1) == nil)
        let start = old.location + 2
        #expect(code.string.substring(with: NSRange(location: start, length: tail.location + 3 - start))
            == "old 🐈\n  new 🐈\n ta")
    }

    @Test func issue197CancelledIndexingDoesNotPublishADiff() async {
        let lines = (1 ... 5000).map { "+line \($0)\n" }.joined()
        let patch = "diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -0,0 +1,5000 @@\n" + lines
        let document = DiffDocument(data: Data(patch.utf8))
        let rows = DiffRows(document: document, threads: [])
        let indexing = Task {
            let index: DiffSelectableText? = await DiffSelectableText.full(
                document: document, rows: rows, visibleSections: [0]
            )
            return index?.paths.count
        }
        indexing.cancel()
        let publishedRows = await indexing.value
        #expect(publishedRows == nil)
    }

    @Test func issue197LocalIndexPreservesTheSourceAtThePressedRow() throws {
        let lines = (1 ... 500).map { "+line \($0)\n" }.joined()
        let patch = "diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -0,0 +1,500 @@\n" + lines
        let document = DiffDocument(data: Data(patch.utf8))
        let rows = DiffRows(document: document, threads: [])
        let focus = IndexPath(item: 300, section: 0)
        let local = DiffSelectableText(document: document, rows: rows, visibleSections: [0], around: focus)
        let full = DiffSelectableText(document: document, rows: rows, visibleSections: [0])
        let range = try #require(local.ranges[focus])
        #expect(!local.isComplete)
        #expect(local.paths.count <= 256)
        #expect(local.string.substring(with: range) == "line 300")
        let fullRange = try #require(full.ranges[focus])
        #expect(full.string.substring(with: fullRange) == "line 300")
    }

    @Test func issue197SkipsFoldedFilesAndJoinsPiecesWithoutNewlines() throws {
        let line = "    " + String(repeating: "word ", count: DiffDocument.wholeBytes / 5 + 1)
        let document = DiffDocument(data: Data("""
        diff --git a/a b/a
        --- a/a
        +++ b/a
        @@ -0,0 +1 @@
        +folded
        diff --git a/b b/b
        --- a/b
        +++ b/b
        @@ -0,0 +1 @@
        +\(line)
        """.utf8))
        var longLines = DiffRows.LongLines()
        let last = try #require(document.lines.last)
        longLines.whole.insert(DiffRows.LineID(last, in: document))
        let rows = DiffRows(document: document, threads: [], longLines: longLines)
        let code = DiffSelectableText(document: document, rows: rows, visibleSections: [1])
        #expect(code.string as String == line)
        #expect(code.ranges.count > 1)
        let unwrapped = DiffRows(document: document, threads: [], longLines: .init(wraps: false))
        #expect(DiffSelectableText(document: document, rows: unwrapped, visibleSections: [1]).string as String == line)
    }
}
