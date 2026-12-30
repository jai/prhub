import Foundation
@testable import PRKit
import SwiftUI
import Testing

#if os(iOS)
    import UIKit
#endif

/// The code stops at its sideways edges: a bounce would pull it off the screen's edge, with the file header cut where
/// the table ends. A finger's bounce can't be driven from a test, so this holds the setting that stops it, on the
/// phone and on the Mac; `PRKitDiffSidewaysUITests` and its recording show what the reader sees.
@MainActor
struct DiffTableEdgeTests {
    @Test func theCodeDoesNotBounceSideways() {
        let line = "+" + String(repeating: "x", count: 200) + "\n"
        let document = DiffDocument(data: Data("diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -0,0 +1 @@\n\(line)".utf8))
        let container = DiffTableContainer(
            document: document, rows: DiffRows(document: document, threads: []), viewed: [], font: .standard,
            onContent: {}, actions: actions
        )
        #if os(iOS)
            #expect(!container.bounces)
        #else
            #expect(container.horizontalScrollElasticity == .none)
        #endif
    }

    /// A sync while the diff is open brings a longer diff: the table draws the new one, never the old one's lines at
    /// the new one's indexes (build 306's crash while scrolling).
    @Test func aNewDiffReplacesTheOneTheTableDraws() {
        let container = container(showing: diff(lines: 3))
        let longer = diff(lines: 40)
        container.update(document: longer, rows: DiffRows(document: longer, threads: []))

        #expect(container.document.lines.count == longer.lines.count)
        #if os(iOS)
            for (section, file) in container.rows.files.enumerated() {
                for row in file.rows.indices {
                    _ = container.tableView(container.table, cellForRowAt: IndexPath(row: row, section: section))
                }
            }
        #endif
    }

    /// A shorter diff drops the box whose line it no longer has.
    @Test func aShorterDiffClosesTheBoxOnALineItLacks() {
        let longer = diff(lines: 40)
        let container = container(showing: longer)
        container.composing = longer.lines.count - 1
        let shorter = diff(lines: 3)
        container.update(document: shorter, rows: DiffRows(document: shorter, threads: []))

        #expect(container.composing == nil)
    }

    /// Every row of a small table, and one past each edge: a scroll is allowed only to a row the table shows.
    @Test func aScrollTargetIsOnlyARowTheTableShows() {
        let shown = [3, 0, 2]
        for section in -1 ... shown.count {
            for row in -1 ... 4 {
                let isShown = DiffScrollTarget.isShown(
                    section: section, row: row, sections: shown.count, rowsIn: { shown[$0] }
                )
                #expect(isShown == (shown.indices.contains(section) && (0 ..< shown[section]).contains(row)))
            }
        }
    }

    #if os(iOS)
        @Test func issue197SourcePositionsSurviveReusedCellsUntilTheDiffChanges() throws {
            let view = container(showing: diff(lines: 150))
            view.frame = CGRect(x: 0, y: 0, width: 390, height: 360)
            view.layoutIfNeeded()
            let table = view.table
            let first = IndexPath(row: 1, section: 0)
            let cell = try #require(table.cellForRow(at: first) as? DiffLineCell)
            let code = cell.label.convert(cell.label.bounds, to: table)
            let start = try #require(table.closestPosition(to: CGPoint(x: code.minX, y: code.midY)))
            let end = try #require(table.position(from: start, offset: 20))
            table.selectedTextRange = table.textRange(from: start, to: end)
            let selection = try #require(table.selectedTextRange)
            let rects = table.selectionRects(for: selection)
            let hasStart = rects.contains { $0.containsStart }
            let hasEnd = rects.contains { $0.containsEnd }
            #expect(hasStart)
            #expect(hasEnd)
            #expect(table.text(in: selection) == "line 1\nline 2\nline 3")

            table.scrollToRow(at: IndexPath(row: 120, section: 0), at: .top, animated: false)
            table.layoutIfNeeded()
            #expect(table.cellForRow(at: first) == nil)
            let restored = try #require(table.selectedTextRange)
            #expect(table.text(in: restored) == "line 1\nline 2\nline 3")
            table.selectAll(nil)
            let all = try #require(table.selectedTextRange)
            #expect(!table.selectionRects(for: all).isEmpty)
            let replacement = diff(lines: 1)
            view.update(document: replacement, rows: DiffRows(document: replacement, threads: []))
            #expect(table.selectedTextRange == nil)
        }

        @Test(arguments: ["x", "🐈"])
        func issue197UnwrappedLongLineCopiesTheWordUnderTheFinger(atCut: String) throws {
            let prefix = "first " + String(repeating: "x", count: DiffDocument.columns - 8)
            let line = prefix + atCut + String(repeating: "y", count: 240)
            let patch = "diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -0,0 +1 @@\n+\(line)\n"
            let document = DiffDocument(data: Data(patch.utf8))
            let rows = DiffRows(document: document, threads: [], longLines: .init(wraps: false))
            let view = DiffTableContainer(
                document: document, rows: rows, viewed: [], font: .standard, onContent: {}, actions: actions
            )
            view.frame = CGRect(x: 0, y: 0, width: 390, height: 360)
            view.layoutIfNeeded()
            let table = view.table
            let cell = try #require(table.cellForRow(at: IndexPath(row: 1, section: 0)) as? DiffLineCell)
            let rect = cell.label.convert(cell.label.bounds, to: table)
            let point = CGPoint(x: rect.minX + 2 * view.metrics.columnWidth, y: rect.midY)
            let position = try #require(table.closestPosition(to: point))
            let direction = UITextDirection(rawValue: UITextStorageDirection.forward.rawValue)
            let word = try #require(table.tokenizer.rangeEnclosingPosition(position, with: .word, inDirection: direction))
            #expect(table.text(in: word) == "first")
            #expect(cell.label.text == prefix + (atCut == "x" ? "x" : "") + "⋯")
        }

        @Test func issue197DownArrowCannotSplitAnEmojiOutsideTheViewport() throws {
            let middle = String(repeating: "+ab\n", count: 29)
            let source = "diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -0,0 +1,31 @@\n+ab\n\(middle)+a🐈b\n"
            let view = container(showing: DiffDocument(data: Data(source.utf8)))
            view.frame = CGRect(x: 0, y: 0, width: 320, height: 360)
            view.layoutIfNeeded()
            let table = view.table
            let start = try #require(table.position(from: table.beginningOfDocument, offset: 2))
            #expect(table.cellForRow(at: IndexPath(row: 31, section: 0)) == nil)
            let end = try #require(table.position(from: start, in: .down, offset: 30))
            let range = try #require(table.textRange(from: start, to: end))
            #expect(table.text(in: range) == "\n" + String(repeating: "ab\n", count: 29) + "a🐈")
        }

        @Test func issue197LargeSelectionExpandsFromTheMiddleWithoutLosingItsStart() throws {
            let view = container(showing: diff(lines: 500))
            view.frame = CGRect(x: 0, y: 0, width: 390, height: 360)
            view.layoutIfNeeded()
            let table = view.table
            let row = IndexPath(row: 250, section: 0)
            table.scrollToRow(at: row, at: .middle, animated: false)
            table.layoutIfNeeded()
            let cell = try #require(table.cellForRow(at: row) as? DiffLineCell)
            let rect = cell.label.convert(cell.label.bounds, to: table)
            let start = try #require(table.closestPosition(to: CGPoint(x: rect.minX, y: rect.midY)))
            let end = try #require(table.position(from: start, offset: 8))
            table.selectedTextRange = table.textRange(from: start, to: end)
            table.scrollToRow(at: IndexPath(row: 450, section: 0), at: .middle, animated: false)
            table.layoutIfNeeded()
            let target = try #require(table.cellForRow(at: IndexPath(row: 450, section: 0)) as? DiffLineCell)
            let next = target.label.convert(target.label.bounds, to: table)
            _ = table.closestPosition(to: CGPoint(x: next.minX, y: next.midY))
            let selection = try #require(table.selectedTextRange)
            #expect(table.text(in: selection) == "line 250")
            table.selectAll(nil)
            let all = try #require(table.selectedTextRange)
            #expect(table.text(in: all) == (1 ... 500).map { "line \($0)" }.joined(separator: "\n"))
        }

        @Test func issue197CopyWhileSelectingAllIncludesTheWholeDiff() async throws {
            let view = container(showing: diff(lines: 500))
            view.frame = CGRect(x: 0, y: 0, width: 390, height: 360)
            view.layoutIfNeeded()
            let table = view.table
            let cell = try #require(table.cellForRow(at: IndexPath(row: 1, section: 0)) as? DiffLineCell)
            let rect = cell.label.convert(cell.label.bounds, to: table)
            let start = try #require(table.closestPosition(to: CGPoint(x: rect.minX, y: rect.midY)))
            let end = try #require(table.position(from: start, offset: 4))
            table.selectedTextRange = table.textRange(from: start, to: end)
            let clipboard = UIPasteboard.general
            let previous = clipboard.string
            defer { clipboard.string = previous }
            clipboard.string = "Before Copy"
            table.selectAll(nil)
            table.copy(nil)
            let expected = (1 ... 500).map { "line \($0)" }.joined(separator: "\n")
            for _ in 0 ..< 50 where clipboard.string == "Before Copy" {
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(clipboard.string == expected)
        }

        @Test func issue197HitNearTheTopOfAWrappedLineUsesThatLine() throws {
            let long = String(repeating: "word ", count: 100)
            let source = "diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -0,0 +1,2 @@\n+short\n+\(long)\n"
            let view = container(showing: DiffDocument(data: Data(source.utf8)))
            view.frame = CGRect(x: 0, y: 0, width: 320, height: 450)
            view.layoutIfNeeded()
            let table = view.table
            let path = IndexPath(row: 2, section: 0)
            let cell = try #require(table.cellForRow(at: path) as? DiffLineCell)
            let rect = cell.label.convert(cell.label.bounds, to: table)
            #expect(rect.height > 3 * view.metrics.rowHeight)
            let position = try #require(table.closestPosition(to: CGPoint(x: rect.minX, y: rect.minY + 5)))
            #expect(table.offset(from: table.beginningOfDocument, to: position) == "short\n".utf16.count)
        }

        /// The box opens on a line of a file that is then folded (viewed): the keyboard's arrival, and a move of the box
        /// to another of its lines, scroll to nothing instead of to a row the table doesn't show (build 344's crash).
        @Test func theBoxOnAFoldedFilesLineScrollsToNothing() {
            let document = diff(lines: 3)
            let folded = DiffTableContainer(
                document: document, rows: DiffRows(document: document, threads: []),
                viewed: Set(DiffRows(document: document, threads: []).files.map(\.path)), font: .standard,
                onContent: {}, actions: actions
            )
            #expect(folded.table.numberOfRows(inSection: 0) == 0)

            folded.update(composing: 0)
            NotificationCenter.default.post(name: UIResponder.keyboardDidShowNotification, object: nil)
            folded.update(composing: 1)

            #expect(folded.composing == 1)
            #expect(!folded.table.safeScroll(to: IndexPath(row: 1, section: 0), at: .bottom, animated: false))
        }

        /// A key line's jump opens a folded file and scrolls to its line; one to a line the diff lacks goes to the file's
        /// top, or to its header while it is folded.
        @Test(arguments: [2, 99, nil] as [Int?])
        func aKeyLinesJumpScrollsOnlyToWhatTheTableShows(line: Int?) {
            let document = diff(lines: 3)
            let rows = DiffRows(document: document, threads: [])
            for viewed in [Set(rows.files.map(\.path)), []] {
                let container = DiffTableContainer(
                    document: document, rows: rows, viewed: viewed, font: .standard, onContent: {}, actions: actions
                )
                container.update(jump: DiffJump(path: rows.files[0].path, line: line, side: .right))
                let opens = viewed.isEmpty || line == 2
                #expect(container.table.numberOfRows(inSection: 0) == (opens ? rows.files[0].rows.count : 0))
            }
        }
    #endif

    #if os(macOS)
        @Test func issue193SelectionCopiesOnlyCodeBetweenEndpointsInEitherDirection() throws {
            let document = DiffDocument(data: Data("""
            diff --git a/a b/a
            --- a/a
            +++ b/a
            @@ -0,0 +1,3 @@
            +  first line
            +    middle
            +  last line
            """.utf8))
            let table = container(showing: document)
            let first = try #require(table.items.indices.first { table.code(at: $0)?.codeLine == 4 })
            let last = try #require(table.items.indices.first { table.code(at: $0)?.codeLine == 6 })
            let start = DiffPosition(row: first, offset: 2)
            let end = DiffPosition(row: last, offset: 6)
            let expected = "first line\n    middle\n  last"
            #expect(table.selectedCode(DiffSelection(anchor: start, head: end)) == expected)
            #expect(table.selectedCode(DiffSelection(anchor: end, head: start)) == expected)
        }

        @Test func issue193SelectionKeepsIndentationAcrossPiecesOfOneLine() throws {
            let code = "    " + String(repeating: "value ", count: DiffDocument.wholeBytes / 6 + 1)
            let document = DiffDocument(data: Data("diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -0,0 +1 @@\n+\(code)\n".utf8))
            let line = try #require(document.lines.last)
            var longLines = DiffRows.LongLines()
            longLines.whole.insert(DiffRows.LineID(line, in: document))
            let rows = DiffRows(document: document, threads: [], longLines: longLines)
            let table = DiffTableContainer(
                document: document, rows: rows, viewed: [], font: .standard, onContent: {}, actions: actions
            )
            let first = try #require(table.items.indices.first { table.code(at: $0)?.codeLine == 4 })
            let last = try #require(table.items.indices.last { table.code(at: $0)?.codeLine == 4 })
            #expect(first < last)
            let range = try #require(table.lineRange(at: last))
            #expect(range.lowerBound == DiffPosition(row: first, offset: 0))
            let selection = DiffSelection(anchor: range.lowerBound, head: range.upperBound)
            #expect(table.selectedCode(selection) == code)
        }

        @Test func issue193NoWrapCopiesTheWholeLineAndSkipsGitMetadata() throws {
            let source = "\t" + String(repeating: "😀", count: DiffDocument.columns) + " end"
            let patch = "diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -0,0 +1 @@\n+\(source)\n\\ No newline at end of file\n"
            let document = DiffDocument(data: Data(patch.utf8))
            let rows = DiffRows(document: document, threads: [], longLines: .init(wraps: false))
            let table = DiffTableContainer(
                document: document, rows: rows, viewed: [], font: .standard, onContent: {}, actions: actions
            )
            table.table.selectAll(nil)
            let selection = try #require(table.table.selection)
            #expect(table.selectedCode(selection) == source)
            let line = try #require(table.lineRange(at: selection.anchor.row))
            #expect(table.selectedCode(DiffSelection(anchor: line.lowerBound, head: line.upperBound)) == source)
        }

        @Test func issue193RebuildingTheSameRowsKeepsTheClickAnchor() {
            let document = diff(lines: 3)
            let table = container(showing: document)
            let caret = DiffPosition(row: 2, offset: 3)
            table.table.selection = DiffSelection(anchor: caret, head: caret)
            table.update(document: document, rows: DiffRows(document: document, threads: []))
            #expect(table.table.selection?.anchor == caret)
        }

        @Test func issue193GutterDragOnWrappedCodeKeepsTheEarlierVisualLines() throws {
            let code = "    " + String(repeating: "value ", count: 20)
            let document = DiffDocument(data: Data("diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -0,0 +1 @@\n+\(code)\n".utf8))
            let table = container(showing: document)
            table.frame = CGRect(x: 0, y: 0, width: 220, height: 800)
            table.tile()
            table.layoutSubtreeIfNeeded()
            let cell = try #require(table.lineView(4) as? DiffLineView)
            cell.frame.size = CGSize(width: 220, height: 160)
            cell.layoutSubtreeIfNeeded()
            #expect(cell.label.bounds.width > 0)
            let first = cell.offsets(at: CGPoint(x: 0, y: 5), clicks: 1)
            let later = cell.offsets(at: CGPoint(x: 0, y: 55), clicks: 1)
            #expect(first.lowerBound == 0)
            #expect(later.lowerBound > 4)
        }

        @Test func issue193SelectionDoesNotSurviveAChangedDiff() {
            let table = container(showing: diff(lines: 3))
            table.table.selectAll(nil)
            #expect(table.table.selection != nil)
            let replacement = diff(lines: 1)
            table.update(document: replacement, rows: DiffRows(document: replacement, threads: []))
            #expect(table.table.selection == nil)
        }
    #endif

    private func container(showing document: DiffDocument) -> DiffTableContainer {
        DiffTableContainer(
            document: document, rows: DiffRows(document: document, threads: []), viewed: [], font: .standard,
            onContent: {}, actions: actions
        )
    }

    private func diff(lines count: Int) -> DiffDocument {
        let added = (1 ... count).map { "+line \($0)\n" }.joined()
        return DiffDocument(data: Data("diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -0,0 +1,\(count) @@\n\(added)".utf8))
    }

    #if os(iOS)
        @Test(arguments: [true, false])
        func codePansKeepEdgeBackAndRestoreTheHostsContentGesture(wasEnabled: Bool) throws {
            let navigation = UINavigationController(rootViewController: UIViewController())
            navigation.pushViewController(UIViewController(), animated: false)
            navigation.loadViewIfNeeded()
            let content = try #require(navigation.interactiveContentPopGestureRecognizer)
            let edge = try #require(navigation.interactivePopGestureRecognizer)
            content.isEnabled = wasEnabled
            let previousDelegate = edge.delegate
            let keeper = BackSwipeKeeper()

            keeper.keep(on: navigation, over: [UIScrollView()])
            #expect(!content.isEnabled)
            #expect(edge.delegate === keeper)
            #expect(keeper.gestureRecognizerShouldBegin(edge))

            keeper.keep(on: nil, over: [])
            #expect(content.isEnabled == wasEnabled)
            #expect(edge.delegate === previousDelegate)
        }
    #endif

    #if os(iOS)
        @Test func issue197FirstPressLarge() async throws {
            let members = (1 ... 10000).map { index in
                let group = ["deploy", "platform", "tools", "security", "support"][index % 5]
                let name = index.isMultiple(of: 9) ? "regional_\(group)_on_call_rotation_\(index)" : "member_\(index)"
                let comment = index.isMultiple(of: 4)
                    ? "# Allow the \(group) group to deploy to staging after a second reviewer confirms the change and the release window opens."
                    : ""
                let reasons = ["", " # previous owner", " # inherited from the staging role"]
                let suffix = reasons[index % reasons.count]
                let indent = String(repeating: " ", count: 2 + index % 3 * 2)
                return "+resource \"access_membership\" \"\(name)\" {\n+\(indent)group  = \"\(group)\"\n+\(indent)member = \"\(name)\"\(suffix)\n+}\n+\(comment)\n"
            }.joined()
            let patch = """
            diff --git a/zero-trust/cloudflare/access/deploy_memberships.tf b/zero-trust/cloudflare/access/deploy_memberships.tf
            --- /dev/null
            +++ b/zero-trust/cloudflare/access/deploy_memberships.tf
            @@ -0,0 +1,50000 @@

            """ + members
            let document = DiffDocument(data: Data(patch.utf8))
            let view = container(showing: document)
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            let controller = UIViewController()
            controller.view = view
            window.rootViewController = controller
            window.isHidden = false
            defer {
                window.isHidden = true
                window.rootViewController = nil
            }
            window.layoutIfNeeded()
            view.layoutIfNeeded()
            let table = view.table
            #expect(table.numberOfRows(inSection: 0) == 50001)
            let row = try #require(table.cellForRow(at: IndexPath(row: 2, section: 0)) as? DiffLineCell)
            let rect = row.label.convert(row.label.bounds, to: table)
            let point = CGPoint(x: rect.minX + 4 * view.metrics.columnWidth, y: rect.midY)
            let time = CACurrentMediaTime()
            try table.measurePress(at: point)
            let elapsed = (CACurrentMediaTime() - time) * 1000
            print("PRESS197 rows=\(table.numberOfRows(inSection: 0)) ms=\(elapsed)")
            #expect(table.selectedTextRange?.isEmpty == false)
            let clipboard = UIPasteboard.general
            clipboard.string = "Before Copy"
            defer { clipboard.string = nil }
            let start = CACurrentMediaTime()
            table.selectAll(nil)
            table.copy(nil)
            let returned = CACurrentMediaTime()
            for _ in 0 ..< 100 where clipboard.string == "Before Copy" {
                try await Task.sleep(for: .milliseconds(10))
            }
            let elapsedCopy = (CACurrentMediaTime() - start) * 1000
            let text = try #require(clipboard.string)
            let expected = members.split(separator: "\n", omittingEmptySubsequences: false)
                .dropLast().map { $0.dropFirst() }.joined(separator: "\n")
            #expect(text == expected)
            print("COPY197 rows=50000 returned=\((returned - start) * 1000) ms total=\(elapsedCopy) ms length=\(text.utf16.count)")
        }
    #endif

    #if os(iOS)
        @Test func issue197PlainScroll() async throws {
            let members = (1 ... 2000).map { index in
                let group = ["deploy", "platform", "tools", "security", "support"][index % 5]
                let name = index.isMultiple(of: 9) ? "regional_\(group)_on_call_rotation_\(index)" : "member_\(index)"
                let comment = index.isMultiple(of: 4)
                    ? "# Allow the \(group) group to deploy to staging after a second reviewer confirms the change and the release window opens."
                    : ""
                let reasons = ["", " # previous owner", " # inherited from the staging role"]
                let suffix = reasons[index % reasons.count]
                let indent = String(repeating: " ", count: 2 + index % 3 * 2)
                return "+resource \"access_membership\" \"\(name)\" {\n+\(indent)group  = \"\(group)\"\n+\(indent)member = \"\(name)\"\(suffix)\n+}\n+\(comment)\n"
            }.joined()
            let patch = """
            diff --git a/zero-trust/cloudflare/access/deploy_memberships.tf b/zero-trust/cloudflare/access/deploy_memberships.tf
            --- /dev/null
            +++ b/zero-trust/cloudflare/access/deploy_memberships.tf
            @@ -0,0 +1,10000 @@

            """ + members
            let document = DiffDocument(data: Data(patch.utf8))
            let view = container(showing: document)
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            let controller = UIViewController()
            controller.view = view
            window.rootViewController = controller
            window.isHidden = false
            defer {
                window.isHidden = true
                window.rootViewController = nil
            }
            window.layoutIfNeeded()
            view.layoutIfNeeded()
            let table = view.table
            #expect(table.numberOfRows(inSection: 0) == 10001)
            let probe = ScrollProbe(table: table)
            let display = CADisplayLink(target: probe, selector: #selector(ScrollProbe.frame(_:)))
            display.add(to: .main, forMode: .common)
            defer { display.invalidate() }
            try await Task.sleep(for: .seconds(1))
            for step in 1 ... 7 {
                probe.step = step
                probe.frameNumber = 0
                probe.last = nil
                probe.lastReuseCount = DiffLineCell.probeReuses
                DiffTextGeometry.hits = 0
                DiffTextGeometry.rects = 0
                DiffTextGeometry.allocations = 0
                DiffTextGeometry.inputQueries = 0
                DiffTextGeometry.codeBuilds = 0
                table.setContentOffset(CGPoint(x: 0, y: CGFloat(step) * 900), animated: true)
                try await Task.sleep(for: .seconds(1))
                probe.trace.append("PLAINCALLS197 scroll=\(step) hits=\(DiffTextGeometry.hits) rects=\(DiffTextGeometry.rects) views=\(DiffTextGeometry.allocations) code=\(DiffTextGeometry.inputQueries) builds=\(DiffTextGeometry.codeBuilds)")
            }
            #expect(table.contentOffset.y > 6000)
            #expect(probe.intervals.count > 30)
            let sorted = probe.intervals.sorted()
            guard !sorted.isEmpty else { return }
            let slow = sorted.filter { $0 > 33 }.count
            let result = "PLAIN197 \(sorted.count) intervals, median \(sorted[sorted.count / 2]) ms, p95 \(sorted[sorted.count * 95 / 100]) ms, max \(sorted.last ?? 0) ms, over 33 ms \(slow)"
            for entry in probe.trace {
                print(entry)
            }
            print(result)
            NSLog("%@", result)

        }

        @Test func issue197ScrollMeasurement() async throws {
            let members = (1 ... 2000).map { index in
                let group = ["deploy", "platform", "tools", "security", "support"][index % 5]
                let name = index.isMultiple(of: 9) ? "regional_\(group)_on_call_rotation_\(index)" : "member_\(index)"
                let comment = index.isMultiple(of: 4)
                    ? "# Allow the \(group) group to deploy to staging after a second reviewer confirms the change and the release window opens."
                    : ""
                let reasons = ["", " # previous owner", " # inherited from the staging role"]
                let suffix = reasons[index % reasons.count]
                let indent = String(repeating: " ", count: 2 + index % 3 * 2)
                return "+resource \"access_membership\" \"\(name)\" {\n+\(indent)group  = \"\(group)\"\n+\(indent)member = \"\(name)\"\(suffix)\n+}\n+\(comment)\n"
            }.joined()
            let patch = """
            diff --git a/zero-trust/cloudflare/access/deploy_memberships.tf b/zero-trust/cloudflare/access/deploy_memberships.tf
            --- /dev/null
            +++ b/zero-trust/cloudflare/access/deploy_memberships.tf
            @@ -0,0 +1,10000 @@

            """ + members
            let document = DiffDocument(data: Data(patch.utf8))
            let view = container(showing: document)
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            let controller = UIViewController()
            controller.view = view
            window.rootViewController = controller
            window.isHidden = false
            defer {
                window.isHidden = true
                window.rootViewController = nil
            }
            window.layoutIfNeeded()
            view.layoutIfNeeded()
            let table = view.table
            #expect(table.numberOfRows(inSection: 0) == 10001)
            let probe = ScrollProbe(table: table)
            let row = try #require(table.cellForRow(at: IndexPath(row: 2, section: 0)) as? DiffLineCell)
            let rect = row.label.convert(row.label.bounds, to: table)
            let point = CGPoint(x: rect.minX + 4 * view.metrics.columnWidth, y: rect.midY)
            let time = CACurrentMediaTime()
            try table.measurePress(at: point)
            let elapsed = (CACurrentMediaTime() - time) * 1000
            print("PRESS197 rows=\(table.numberOfRows(inSection: 0)) ms=\(elapsed)")
            #expect(table.selectedTextRange?.isEmpty == false)
            table.selectAll(nil)
            try await Task.sleep(for: .milliseconds(300))
            let display = CADisplayLink(target: probe, selector: #selector(ScrollProbe.frame(_:)))
            display.add(to: .main, forMode: .common)
            defer { display.invalidate() }
            try await Task.sleep(for: .seconds(1))
            for step in 1 ... 7 {
                probe.step = step
                probe.frameNumber = 0
                probe.last = nil
                probe.lastReuseCount = DiffLineCell.probeReuses
                DiffTextGeometry.hits = 0
                DiffTextGeometry.rects = 0
                DiffTextGeometry.allocations = 0
                DiffTextGeometry.inputQueries = 0
                DiffTextGeometry.codeBuilds = 0
                table.setContentOffset(CGPoint(x: 0, y: CGFloat(step) * 900), animated: true)
                try await Task.sleep(for: .seconds(1))
                probe.trace.append("CALLS197 scroll=\(step) hits=\(DiffTextGeometry.hits) rects=\(DiffTextGeometry.rects) views=\(DiffTextGeometry.allocations) code=\(DiffTextGeometry.inputQueries) builds=\(DiffTextGeometry.codeBuilds)")
            }
            #expect(table.contentOffset.y > 6000)
            #expect(probe.intervals.count > 30)
            let sorted = probe.intervals.sorted()
            guard !sorted.isEmpty else { return }
            let slow = sorted.filter { $0 > 33 }.count
            let result = "SCROLL197 \(sorted.count) intervals, median \(sorted[sorted.count / 2]) ms, p95 \(sorted[sorted.count * 95 / 100]) ms, max \(sorted.last ?? 0) ms, over 33 ms \(slow)"
            for entry in probe.trace {
                print(entry)
            }
            print(result)
            NSLog("%@", result)

        }

        @MainActor
        private final class ScrollProbe: NSObject {
            let table: UITableView
            var last: CFTimeInterval?
            var previousOffset: CGFloat = 0
            var intervals: [Double] = []
            var trace: [String] = []
            var frameNumber = 0
            var step = 0
            var lastReuseCount = 0

            init(table: UITableView) {
                self.table = table
            }

            @objc func frame(_ display: CADisplayLink) {
                let current = table.contentOffset.y
                guard current != previousOffset else {
                    last = nil
                    return
                }
                frameNumber += 1
                let reuses = DiffLineCell.probeReuses - lastReuseCount
                if let last, current > 900 {
                    let duration = (display.timestamp - last) * 1000
                    intervals.append(duration)
                    trace.append("FRAME197 scroll=\(step) frame=\(frameNumber) from=\(previousOffset) to=\(current) reuse=\(reuses) hits=\(DiffTextGeometry.hits) rects=\(DiffTextGeometry.rects) views=\(DiffTextGeometry.allocations) ms=\(duration)")
                }
                lastReuseCount = DiffLineCell.probeReuses
                previousOffset = current
                last = display.timestamp
            }
        }
    #endif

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
