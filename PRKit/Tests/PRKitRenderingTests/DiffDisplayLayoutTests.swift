import Foundation
@testable import PRKit
import SwiftUI
import Testing
#if os(iOS)
    import UIKit
#else
    import AppKit
#endif

/// Diff readability guarantees: deeply indented wrapped lines never open with a blank first line, configurable line
/// numbers tighten the left gutter on narrow screens, landscape width reflows wrapped lines into fewer rows, and long
/// scrolled file headers fade softly at their scrolled edge instead of hard-clipping mid-glyph.
@MainActor
struct DiffDisplayLayoutTests {
    private static let indentedPolicyDiff = """
    diff --git a/infrastructure/policies/storage/prevent-destructive-policy.json b/infrastructure/policies/storage/prevent-destructive-policy.json
    new file mode 100644
    --- /dev/null
    +++ b/infrastructure/policies/storage/prevent-destructive-policy.json
    @@ -0,0 +1,14 @@
    +{
    +  "Version": "2026-01-01",
    +  "Statement": [
    +    {
    +      "Sid": "DenyObjectDeletesExceptLockfiles",
    +      "Effect": "Deny",
    +      "Action": "storage:Delete*",
    +      "NotResource": [
    +        "arn:example:storage:::demo-terraform-state/*.tflock",
    +        "arn:example:storage:::demo-serverless-state/*.tflock",
    +        "arn:example:storage:::analytics-warehouse-integration/production/*.tflock"
    +      ]
    +    }
    +  ]
    +}

    """

    /// Deeply indented unbroken tokens (like storage ARNs in JSON) must start on line 1 beside their line number and
    /// `+` sign, never on line 2 below a blank first line.
    @Test(arguments: [CGFloat(12), 16, 20])
    func deeplyIndentedWrappedLinesNeverOpenWithABlankFirstLine(size: CGFloat) throws {
        let table = try LongLineTable(diff: Self.indentedPolicyDiff, fontSize: size, width: 402)
        let wrap = try #require(table.container.wrap)
        let arnLines = table.document.lines.indices.filter {
            table.document.text(of: table.document.lines[$0]).contains("arn:example:storage:")
        }
        #expect(arnLines.count == 3)
        for lineIndex in arnLines {
            let text = wrap.text(line: lineIndex, piece: 0, of: table.document)
            let fragments = Self.lineFragments(of: text, width: wrap.width)
            #expect(!fragments.isEmpty)
            let first = try #require(fragments.first)
            #expect(!first.trimmingCharacters(in: .whitespaces).isEmpty, "line \(lineIndex) must not have a blank first row: \(fragments)")
            #expect(first.hasPrefix(#""arn:example:"#), "line \(lineIndex) starts with its token on row 1: \(first)")
        }
    }

    #if os(iOS)
        @Test func deeplyIndentedWrappedLinesHaveNoBlankFirstLineAtXXXL() throws {
            let document = DiffDocument(data: Data(Self.indentedPolicyDiff.utf8))
            let metrics = DiffMetrics(
                .standard, traits: UITraitCollection(preferredContentSizeCategory: .extraExtraExtraLarge),
                lineNumbers: .compact
            )
            let wrap = DiffWrap(metrics: metrics, width: metrics.codeWidth(inRow: 402, digits: document.lineNumberDigits))
            let lineIndex = try #require(document.lines.indices.first {
                document.text(of: document.lines[$0]).contains("arn:example:storage:")
            })
            let fragments = Self.lineFragments(of: wrap.text(line: lineIndex, piece: 0, of: document), width: wrap.width)
            #expect(fragments.count >= 2)
            #expect(!fragments[0].trimmingCharacters(in: .whitespaces).isEmpty)
            #expect(fragments[0].hasPrefix(#""arn:example:"#))
            #expect(metrics.codeX(digits: document.lineNumberDigits) < 60, "compact gutter stays under 60 pt at XXXL")
        }

        @Test func longFileHeaderFadesScrolledEdgeAndClearsFadeWhenPathFits() throws {
            let long = "infrastructure/policies/storage/prevent-destructive-policy.json"
            let short = "src/store.ts"
            let metrics = DiffMetrics(
                .standard, traits: UITraitCollection(preferredContentSizeCategory: .extraExtraExtraLarge),
                lineNumbers: .compact
            )

            let longHeader = DiffFileHeader(reuseIdentifier: DiffFileHeader.identifier)
            longHeader.configure(
                DiffRows.File(path: long, change: .init(added: 14, removed: 0), rows: []),
                section: 0, isCollapsed: false, isViewed: false, metrics: metrics
            )
            longHeader.pin(toVisibleWidth: 402, offsetX: 0)
            let longScroll = try #require(Self.scrollViews(in: longHeader).first)
            let longRoom = try #require(longScroll.superview)
            #expect(longScroll.contentOffset.x > 1)
            #expect(longRoom.layer.mask is CAGradientLayer, "scrolled path applies a soft edge fade mask")

            let shortHeader = DiffFileHeader(reuseIdentifier: DiffFileHeader.identifier)
            shortHeader.configure(
                DiffRows.File(path: short, change: .init(added: 2, removed: 1), rows: []),
                section: 0, isCollapsed: false, isViewed: false, metrics: metrics
            )
            shortHeader.pin(toVisibleWidth: 402, offsetX: 0)
            let shortScroll = try #require(Self.scrollViews(in: shortHeader).first)
            let shortRoom = try #require(shortScroll.superview)
            #expect(shortScroll.contentOffset.x == 0)
            #expect(shortRoom.layer.mask == nil, "fitting path needs no fade mask")
        }

        @Test func landscapeWidthExpandsCodeRoomAndReducesWrappedRowHeight() throws {
            let portrait = try LongLineTable(diff: Self.indentedPolicyDiff, fontSize: 16, width: 402)
            let landscape = try LongLineTable(diff: Self.indentedPolicyDiff, fontSize: 16, width: 756)
            // Line 14 ("arn:example:storage:::analytics-warehouse-integration/production/*.tflock") is row 11 in file 0.
            let portraitRow = try portrait.row(11, ofFile: 0)
            let landscapeRow = try landscape.row(11, ofFile: 0)

            #expect(landscapeRow.labelFrame.width > portraitRow.labelFrame.width + 300)
            #expect(landscapeRow.height < portraitRow.height, "landscape wraps into fewer lines")
        }

        private static func scrollViews(in view: UIView) -> [UIScrollView] {
            view.subviews.flatMap { ($0 as? UIScrollView).map { [$0] } ?? scrollViews(in: $0) }
        }
    #endif

    private static func lineFragments(of text: NSAttributedString, width: CGFloat) -> [String] {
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
