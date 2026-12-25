#if os(macOS)
    import AppKit
    @testable import PRHubCore
    @testable import PRKit
    import SwiftUI
    import Testing

    /// Exercise the Mac table with the app's checkout fixture, including its review comment and two files.
    @MainActor
    struct PRHubMacSelectionTests {
        private func checkout() throws -> DiffTableContainer {
            let sample = try #require(PRSampleSet.prHub.samples.first { $0.row.number == 412 })
            let detail = try PullRequestDetail.decode(Data(sample.detail.utf8))
            let document = DiffDocument(data: Data(sample.diff.utf8))
            let pending = PRPendingDevice().comments(over: detail.pendingReview.comments)
            let rows = DiffRows(document: document, threads: [], pending: pending)
            return DiffTableContainer(
                document: document, rows: rows, viewed: [], font: .standard, onContent: {},
                actions: DiffActions(
                    folds: FoldSet(), setViewed: { _, _ in }, openURL: OpenURLAction { _ in .handled },
                    text: { _ in .constant("") }, replyText: { _ in .constant(nil) }, compose: { _ in }, closeNote: {},
                    isReviewed: { _ in false }, setReviewed: { _, _ in }, explain: nil, setBarsHidden: { _ in },
                    setKeyboardUp: { _ in }, pending: .none, reply: { _, _ in }, setResolved: { _, _ in },
                    showsFileOnTop: { _ in }
                )
            )
        }

        private func mouse(
            _ type: NSEvent.EventType, clicks: Int = 1, modifiers: NSEvent.ModifierFlags = []
        ) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
                context: nil, eventNumber: 0, clickCount: clicks, pressure: 0
            ))
        }

        @Test func issue193AHitInTheBoundsAloneCannotActivateTheRow() throws {
            let row = PRRowClickObserver.RowView()
            try row.handle(mouse(.leftMouseDown), inside: true)
            try row.handle(mouse(.leftMouseUp), inside: true)
            #expect(row.pending == nil)
        }

        @Test func issue193KeyboardActivatesTheRowOnlyForUnmodifiedSpaceAndReturn() throws {
            let row = PRRowClickObserver.RowView()
            var actions = 0
            row.action = { actions += 1 }
            for key in [" ", "\r"] {
                let event = try #require(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                    context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0
                ))
                row.keyDown(with: event)
            }
            #expect(actions == 2)
        }

        @Test func issue193SecondClickCancelsThePendingRowAction() throws {
            let row = PRRowClickObserver.RowView()
            try row.handle(mouse(.leftMouseDown), inside: true)
            try row.handle(mouse(.leftMouseUp), inside: true)
            row.tap()
            let action = try #require(row.pending)
            #expect(!action.isCancelled)
            try row.handle(mouse(.leftMouseDown, clicks: 2), inside: true)
            #expect(action.isCancelled)
            try row.handle(mouse(.leftMouseUp, clicks: 2), inside: true)
            row.tap()
            try row.handle(mouse(.leftMouseDown, clicks: 3), inside: true)
            try row.handle(mouse(.leftMouseUp, clicks: 3), inside: true)
            row.tap()
            #expect(row.pending == nil)
        }

        @Test func issue193DragAndClearingClickLeaveTheRowIdle() throws {
            let row = PRRowClickObserver.RowView()
            let down = try mouse(.leftMouseDown)
            let up = try mouse(.leftMouseUp)
            row.handle(down, inside: true)
            try row.handle(mouse(.leftMouseDragged), inside: true)
            row.handle(up, inside: true)
            row.tap()
            #expect(row.pending == nil)
            row.handle(down, inside: true)
            row.handle(up, inside: true)
            row.tap()
            #expect(row.pending == nil)
            try row.handle(mouse(.leftMouseDown, modifiers: .shift), inside: true)
            row.handle(up, inside: true)
            row.tap()
            #expect(row.pending == nil)
            row.handle(down, inside: false)
            row.handle(down, inside: true)
            row.handle(up, inside: true)
            row.tap()
            #expect(row.pending != nil)
            row.stopMonitoring()
        }

        @Test func issue193SelectAllIncludesBothFilesWithoutGitMetadata() throws {
            let diff = try checkout()
            diff.table.selectAll(nil)
            let selection = try #require(diff.table.selection)
            let copied = diff.selectedCode(selection)
            #expect(copied.contains("import { useState }"))
            #expect(copied.contains("export async function retryPayment(orderId)"))
            #expect(!copied.contains("@@"))
            #expect(!copied.contains("diff --git"))
        }

        @Test func issue193SelectionSkipsTheHostedReviewComment() throws {
            let diff = try checkout()
            let comment = try #require(diff.items.indices.first { index in
                guard case let .row(section, row) = diff.items[index] else {
                    return false
                }
                if case .draft = diff.row(section: section, row: row) {
                    return true
                }
                return false
            })
            let selection = DiffSelection(
                anchor: DiffPosition(row: comment - 1, offset: 0),
                head: DiffPosition(row: comment + 1, offset: Int.max)
            )
            let copied = diff.selectedCode(selection)
            #expect(copied.contains("return api.post"))
            #expect(!copied.contains("Should a retry stop"))
            #expect(copied.components(separatedBy: "\n").count == 2)
        }

        @Test func issue193EditMenuValidatesCopyAgainstTheActualRange() throws {
            let diff = try checkout()
            let copy = NSMenuItem(title: "Copy", action: #selector(ClickableTableView.copy(_:)), keyEquivalent: "")
            let all = NSMenuItem(title: "Select All", action: #selector(ClickableTableView.selectAll(_:)), keyEquivalent: "")
            #expect(diff.table.validateUserInterfaceItem(all))
            #expect(!diff.table.validateUserInterfaceItem(copy))
            diff.table.selectAll(nil)
            #expect(diff.table.validateUserInterfaceItem(copy))
            diff.table.resetSelection()
            #expect(!diff.table.validateUserInterfaceItem(copy))
        }

        @Test func issue193FoldedFilesAreExcludedFromSelectAll() throws {
            let diff = try checkout()
            diff.toggleFile(0)
            diff.table.selectAll(nil)
            let selection = try #require(diff.table.selection)
            let copied = diff.selectedCode(selection)
            #expect(!copied.contains("import { useState }"))
            #expect(copied.contains("export async function retryPayment(orderId)"))
        }

        @Test func issue193CopyPreservesThePasteboardWithOnlyACaret() throws {
            let diff = try checkout()
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            board.setString("Previous copy", forType: .string)
            let caret = DiffPosition(row: 2, offset: 3)
            diff.table.selection = DiffSelection(anchor: caret, head: caret)
            diff.table.copySelection(to: board)
            #expect(board.string(forType: .string) == "Previous copy")
        }

        @Test func issue193CopyWritesTheExactRangeToAPasteboard() throws {
            let diff = try checkout()
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            let first = try #require(diff.items.indices.first { diff.code(at: $0) != nil })
            diff.table.selection = DiffSelection(
                anchor: DiffPosition(row: first, offset: 0),
                head: DiffPosition(row: first + 1, offset: Int.max)
            )
            diff.table.copySelection(to: board)
            #expect(board.string(forType: .string) == "import { useState } from \"react\";\nimport { retryPayment } from \"./payments\";")
        }

        @Test func issue193ClosingAFileInvalidatesAnExistingSelection() throws {
            let diff = try checkout()
            diff.table.selectAll(nil)
            diff.toggleFile(0)
            #expect(diff.table.selection == nil)
        }

        @Test func issue193ChangingWrapModeInvalidatesTheOldRowOffsets() throws {
            let diff = try checkout()
            diff.table.selectAll(nil)
            let rows = DiffRows(
                document: diff.document, threads: [], pending: diff.rows.pending, longLines: .init(wraps: false)
            )
            diff.update(document: diff.document, rows: rows)
            #expect(diff.table.selection == nil)
            diff.table.selectAll(nil)
            let selection = try #require(diff.table.selection)
            #expect(diff.selectedCode(selection).contains("await retryPayment(order.id);"))
        }
    }
#endif
