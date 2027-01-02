import Foundation
@testable import PRKit
import SwiftUI
import Testing

/// On the Mac a key line shown from Key lines opens its note in view, under its line, with the key lines strip above the
/// table, in a diff the height of CI's; a scroll straight after it stays, and so does the note
/// (`PRHubMacDiffLayoutUITests`: the note went, or the diff didn't scroll).
@MainActor
@Suite(.serialized)
struct MacKeyLineJumpTests {
    #if os(macOS)
        /// What the app's screen does: the page follows the session's rows.
        private struct Page: View {
            let session: PRSession
            var body: some View {
                if case let .document(document, rows) = session.content?.diff {
                    PRDiffPage(session: session, document: document, rows: rows)
                }
            }
        }

        private func container(in view: NSView) -> DiffTableContainer? {
            (view as? DiffTableContainer) ?? view.subviews.lazy.compactMap { container(in: $0) }.first
        }

        @Test(arguments: [false, true])
        func aKeyLineShownFromKeyLinesOpensItsNoteInView(_ asTheAppShowsIt: Bool) async throws {
            // The diff as tall as in CI's window, under the PR's review bar: 382 points.
            let size = CGSize(width: 1024, height: 482)
            let (session, _) = try await PRSamplePage.session(PRSamplePage.detail())
            let page: AnyView = asTheAppShowsIt
                ? AnyView(NavigationStack { PRDiffScreen(session: session) }) : AnyView(Page(session: session))
            let window = try DrawnWindow(page, size: size, in: .light)
            defer { window.close() }
            let item = try #require(session.keyLineItems.first)
            try await Task.sleep(for: .milliseconds(300))
            let table = try #require(window.window.contentView.flatMap(container(in:)))
            session.show(item)
            for _ in 0 ..< 250 where table.rows.note == nil {
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(table.rows.note?.id == item.id, "the rows carry the note")
            let note = table.items.firstIndex {
                guard case let .row(section, row) = $0 else { return false }
                return table.rows.files[section].rows[row] == .note
            }
            let noteIndex = try #require(note, "the note has a row: \(table.items.count) rows")
            let visible = table.table.rows(in: table.table.visibleRect)
            let place = "note row \(noteIndex), visible \(visible.location)..<\(visible.location + visible.length), "
                + "clip \(table.contentView.bounds), table \(table.frame), note rect \(table.table.rect(ofRow: noteIndex))"
            #expect(NSLocationInRange(noteIndex, visible), "the note is in view: \(place)")
            print("MacKeyLineJump app=\(asTheAppShowsIt): \(place)")

            // Then a scroll down the diff as soon as the note is in, as the UI test's: nothing takes it back. (The clip
            // view's scroll, as a wheel's ends in: an offscreen window takes no wheel events.)
            let before = table.contentView.bounds.minY
            let end = max(table.table.bounds.height + table.contentInsets.bottom - table.contentView.bounds.height, 0)
            let target = min(before + 160, end)
            table.contentView.scroll(to: NSPoint(x: 0, y: target))
            table.reflectScrolledClipView(table.contentView)
            for _ in 0 ..< 10 {
                try await Task.sleep(for: .milliseconds(100))
            }
            let after = table.contentView.bounds.minY
            print("MacKeyLineJump app=\(asTheAppShowsIt) scroll: \(before) -> \(target), then \(after)")
            #expect(target > before + 10, "room to scroll: \(before), end \(end)")
            #expect(abs(after - target) < 1, "the diff stays scrolled: \(before) -> \(target), then \(after)")
            #expect(table.rows.note?.id == item.id, "and the note stays")
        }
    #endif
}
