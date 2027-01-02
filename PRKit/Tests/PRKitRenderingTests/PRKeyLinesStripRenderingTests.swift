import Foundation
@testable import PRKit
import SwiftUI
import Testing

/// The Mac's diff with its key lines (DESIGN.md, A key line): the key lines strip is a row above the table, and each
/// key line's number cell has the accent down its edge, drawn in a window that is never shown, in light and dark. Each keeps its
/// picture. The phone's and the iPad's, with their bars, are `PRKitKeyLinesStripUITests`'.
@MainActor
@Suite(.serialized)
struct PRKeyLinesStripRenderingTests {
    #if os(macOS)
        private static let size = CGSize(width: 1100, height: 640)

        @Test(arguments: [ColorScheme.light, .dark])
        func theMacsDiffMarksEachKeyLineAndPinsTheStripAboveIt(_ scheme: ColorScheme) async throws {
            let (session, document) = try await PRSamplePage.session(PRSamplePage.detail())
            guard case let .document(_, rows) = session.content?.diff else {
                Issue.record("the sample's diff is read")
                return
            }
            #expect(rows.keyLines.count == 3, "the three key lines the diff shows are marked, no note open")
            let window = try DrawnWindow(
                PRDiffPage(session: session, document: document, rows: rows), size: Self.size, in: scheme
            )
            defer { window.close() }
            let bitmap = try await window.picture(named: "key-lines-strip-mac-\(scheme)")
            let scale = window.scale(of: bitmap)
            var environment = EnvironmentValues()
            environment.colorScheme = scheme
            let accent = Pixel(Color(platform: DiffStyle.keyLineMark).resolve(in: environment))
            let isAccent = { (pixel: Pixel) in pixel.distance(to: accent) <= 30 }

            // The number cells: down their accent edge at the diff's leading edge, below the strip, runs of the accent;
            // and only there, not across the code beside them.
            let edge = Int(DiffStyle.keyLineEdgeWidth / 2 * scale)
            let code = Int(Self.size.width * 0.5 * scale)
            let codeRuns = (Int(PRStyle.rowHeight * scale) ..< bitmap.height).filter { isAccent(bitmap[code, $0]) }
            #expect(codeRuns.isEmpty, "the code beside a key line keeps its own ground")
            let below = Int(PRStyle.rowHeight * scale)
            var runs = 0
            var inRun = false
            for row in below ..< bitmap.height {
                let hit = isAccent(bitmap[edge, row])
                if hit, !inRun {
                    runs += 1
                }
                inRun = hit
            }
            #expect(runs == rows.keyLines.count, "a number cell for each key line: \(runs) runs of \(accent)")

            // The strip: its accent square, along its row at the top (its words are ink).
            let strip = (0 ..< below).contains { row in
                (0 ..< bitmap.width).contains { isAccent(bitmap[$0, row]) }
            }
            #expect(strip, "the strip's accent square above the table")
        }
    #endif
}
