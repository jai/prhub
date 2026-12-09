import Foundation
@testable import PRKit
import SwiftUI
import Testing

/// Regression tests for `PRFileList.row`: concatenating interpolated `Text` values with `+` turned each `Text` into
/// its Swift `String(describing:)` representation (`"Text(storage: ...)"`), filling the row with debug garbage.
@MainActor
struct PRFileListRowRenderingTests {
    private static let width: CGFloat = PanelStyle.width
    private static let scale: CGFloat = 2

    private func render(_ view: some View, in scheme: ColorScheme) throws -> (bitmap: Bitmap, image: CGImage) {
        let content = view
            .frame(width: Self.width)
            .background(Color.groundCard)
            .environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: content)
        renderer.scale = Self.scale
        let image = try renderer.settledImage()
        return try (Bitmap(image), image)
    }

    private func pixel(_ points: CGFloat) -> Int {
        Int((points * Self.scale).rounded())
    }

    private func inkedColumns(in bitmap: Bitmap, against ground: Pixel, columns: Range<Int>) -> [Int] {
        columns.filter { column in
            (0 ..< bitmap.height).contains { bitmap[column, $0].distance(to: ground) >= 40 }
        }
    }

    /// A short root filename like `README.md` occupies only a narrow leading band and leaves empty space before the
    /// diff counts; the old `Text` + `+` bug expanded it to ~180 characters of `"Text(storage: ...)"` across two lines.
    @Test(arguments: [ColorScheme.light, .dark])
    func shortFilenameRendersCleanlyWithoutTextStorageDescription(_ scheme: ColorScheme) throws {
        let file = DiffRows.File(path: "README.md", change: .init(added: 4, removed: 1), rows: [])
        let row = PRFileList(files: [file], viewed: [file.path], show: { _ in }).row(file)
        let draw = try render(row, in: scheme)
        try Attachment.record(draw.image.png(), named: "file-list-row-short-\(scheme).png")

        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        let card = Pixel(Color.groundCard.resolve(in: environment))

        // Mid-row gap between the short filename and the trailing +4 −1 counts must be clean card background.
        let middleGap = inkedColumns(in: draw.bitmap, against: card, columns: pixel(150) ..< pixel(240))
        #expect(middleGap.isEmpty, "short path leaves clean space in the middle of the row: \(middleGap.count) inked cols")
    }

    /// A nested path keeps its directory quiet (`inkQuiet`) and filename crisp (`ink`) without wrapping into garbage.
    @Test(arguments: [ColorScheme.light, .dark])
    func nestedPathRendersMutedDirectoryAndReadableFilename(_ scheme: ColorScheme) throws {
        let file = DiffRows.File(
            path: "src/checkout/Checkout.tsx", change: .init(added: 12, removed: 3), rows: []
        )
        let row = PRFileList(files: [file], viewed: [file.path], show: { _ in }).row(file)
        let draw = try render(row, in: scheme)
        try Attachment.record(draw.image.png(), named: "file-list-row-nested-\(scheme).png")

        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        let card = Pixel(Color.groundCard.resolve(in: environment))

        // Directory sits in the leading third after the icon; filename sits to its right with stronger contrast.
        let directoryCols = pixel(40) ..< pixel(110)
        let fileNameCols = pixel(140) ..< pixel(210)
        let dirContrast = maxContrast(in: draw.bitmap, columns: directoryCols, against: card)
        let nameContrast = maxContrast(in: draw.bitmap, columns: fileNameCols, against: card)
        #expect(dirContrast > 1.5, "directory text is visible: \(dirContrast):1")
        #expect(nameContrast > dirContrast, "filename (\(nameContrast):1) stands out over quiet directory (\(dirContrast):1)")
        #expect(draw.bitmap.height == pixel(44), "single-line nested path fits the 44 pt row height")
    }

    private func maxContrast(in bitmap: Bitmap, columns: Range<Int>, against ground: Pixel) -> Double {
        var best = 1.0
        for row in 0 ..< bitmap.height {
            for column in columns {
                best = max(best, bitmap[column, row].contrast(with: ground))
            }
        }
        return best
    }
}
