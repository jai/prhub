import Foundation
@testable import PRKit
import SwiftUI
import Testing
#if os(iOS)
    import UIKit
#else
    import AppKit
#endif

@MainActor
struct DiffLineNumberTests {
    @Test(arguments: [CGFloat(9), 12, 20])
    func rowsShowBothFileVersionsWithoutCoveringCode(size: CGFloat) throws {
        let document = DiffDocument(data: Data("""
        diff --git a/file.txt b/file.txt
        --- a/file.txt
        +++ b/file.txt
        @@ -99999,2 +999999,2 @@
         context
        -old
        +new
        \\ No newline at end of file
        @@ -0,0 +1 @@
        +first

        """.utf8))
        let container = DiffTableContainer(
            document: document, rows: DiffRows(document: document, threads: []), viewed: [],
            font: DiffFont(face: .menlo, size: size), onContent: {}, actions: actions
        )
        container.update(font: DiffFont(face: .menlo, size: size), lineNumbers: .both)
        let expected = [("", "", ""), ("99999", "999999", ""), ("100000", "", "-"), ("", "1000000", "+"), ("", "", ""), ("", "", ""), ("", "1", "+")]
        var codePositions: [CGFloat] = []
        for (row, numbers) in expected.enumerated() {
            let index = row + 3
            #if os(iOS)
                let cell = try #require(container.lineCell(index, at: IndexPath(row: row, section: 0)) as? DiffLineCell)
                cell.frame = CGRect(x: 0, y: 0, width: 500, height: 60)
                cell.layoutIfNeeded()
                #expect(cell.oldNumber.text == numbers.0)
                #expect(cell.newNumber.text == numbers.1)
                #expect(cell.sign.text == numbers.2)
                #expect(cell.label.text == document.codeText(of: document.lines[index]))
                #expect(cell.oldNumber.sizeThatFits(.zero).width <= cell.oldNumber.frame.width)
                #expect(cell.newNumber.sizeThatFits(.zero).width <= cell.newNumber.frame.width)
            #else
                let cell = try #require(container.lineView(index) as? DiffLineView)
                cell.frame = NSRect(x: 0, y: 0, width: 500, height: 60)
                cell.layoutSubtreeIfNeeded()
                #expect(cell.oldNumber.stringValue == numbers.0)
                #expect(cell.newNumber.stringValue == numbers.1)
                #expect(cell.sign.stringValue == numbers.2)
                #expect(cell.label.stringValue == document.codeText(of: document.lines[index]))
                #expect(cell.oldNumber.fittingSize.width <= cell.oldNumber.frame.width)
                #expect(cell.newNumber.fittingSize.width <= cell.newNumber.frame.width)
            #endif
            #expect(cell.oldNumber.frame.maxX < cell.newNumber.frame.minX)
            #expect(cell.newNumber.frame.maxX < cell.sign.frame.minX)
            #expect(cell.sign.frame.maxX <= cell.label.frame.minX)
            #expect(cell.oldNumber.font == cell.label.font)
            #expect(cell.newNumber.font == cell.label.font)
            codePositions.append(cell.label.frame.minX)
        }
        #expect(Set(codePositions).count == 1)
    }

    @Test func compactAndOffModesTightenTheGutterAndKeepLineNumbersReadable() throws {
        let document = DiffDocument(data: Data("""
        diff --git a/file.txt b/file.txt
        --- a/file.txt
        +++ b/file.txt
        @@ -10,2 +20,2 @@
        -old
        +new

        """.utf8))
        let font = DiffFont(face: .menlo, size: 12)
        let container = DiffTableContainer(
            document: document, rows: DiffRows(document: document, threads: []), viewed: [],
            font: font, onContent: {}, actions: actions
        )
        container.frame = CGRect(x: 0, y: 0, width: 402, height: 200)

        let both = try measureGutter(.both, font: font, in: container)
        let compact = try measureGutter(.compact, font: font, in: container)
        let off = try measureGutter(.off, font: font, in: container)

        #expect(compact.removedNum == "10", "compact mode shows old line number on deletions")
        #expect(compact.addedNum == "20", "compact mode shows new line number on additions")
        #expect(off.removedNum.isEmpty && off.addedNum.isEmpty, "off mode hides line numbers")
        #expect(off.labelMinX < compact.labelMinX && compact.labelMinX < both.labelMinX)
        #expect(both.oldMinX == DiffStyle.lineInset)
    }

    private struct MeasuredGutter {
        let oldMinX: CGFloat
        let labelMinX: CGFloat
        let removedNum: String
        let addedNum: String
    }

    private func measureGutter(
        _ mode: DiffLineNumbers, font: DiffFont, in container: DiffTableContainer
    ) throws -> MeasuredGutter {
        container.update(font: font, lineNumbers: mode)
        #if os(iOS)
            container.layoutIfNeeded()
            let removed = try #require(
                container.tableView(container.table, cellForRowAt: IndexPath(row: 2, section: 0)) as? DiffLineCell
            )
            let added = try #require(
                container.tableView(container.table, cellForRowAt: IndexPath(row: 3, section: 0)) as? DiffLineCell
            )
            for cell in [removed, added] {
                cell.frame = CGRect(x: 0, y: 0, width: 402, height: 30)
                cell.layoutIfNeeded()
            }
            return MeasuredGutter(
                oldMinX: removed.oldNumber.frame.minX, labelMinX: added.label.frame.minX,
                removedNum: removed.newNumber.text ?? "", addedNum: added.newNumber.text ?? ""
            )
        #else
            container.tile()
            let removed = try #require(container.lineView(4) as? DiffLineView)
            let added = try #require(container.lineView(5) as? DiffLineView)
            for cell in [removed, added] {
                cell.frame = NSRect(x: 0, y: 0, width: 402, height: 30)
                cell.layoutSubtreeIfNeeded()
            }
            return MeasuredGutter(
                oldMinX: removed.oldNumber.frame.minX, labelMinX: added.label.frame.minX,
                removedNum: removed.newNumber.stringValue, addedNum: added.newNumber.stringValue
            )
        #endif
    }

    private var actions: DiffActions {
        DiffActions(
            folds: FoldSet(), setViewed: { _, _ in }, openURL: OpenURLAction { _ in .handled },
            text: { _ in .constant("") }, replyText: { _ in .constant(nil) }, compose: { _ in }, closeNote: {},
            isReviewed: { _ in false }, setReviewed: { _, _ in }, explain: nil, setBarsHidden: { _ in },
            setKeyboardUp: { _ in }, pending: .none, reply: { _, _ in }, setResolved: { _, _ in },
            showsFileOnTop: { _ in }
        )
    }
}
