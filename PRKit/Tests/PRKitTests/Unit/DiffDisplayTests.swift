import DurableNetworking
import Foundation
@testable import PRKit
import PRKitDesign
import PRKitTestSupport
import Testing
#if os(iOS)
    import UIKit
#else
    import AppKit
#endif

/// Diff display layout rules: configurable line-number gutter widths, sign and code-text extraction, blank-first-line
/// prevention on deeply indented wrapped lines, font presets, and wrap-mode preference persistence.
@MainActor
struct DiffDisplayTests {
    private static let indentedJSONDiff = """
    diff --git a/policies/storage-policy.json b/policies/storage-policy.json
    new file mode 100644
    --- /dev/null
    +++ b/policies/storage-policy.json
    @@ -0,0 +1,6 @@
    +{
    +  "Statement": [
    +    {
    +          "arn:example:storage:::demo-terraform-state/*.tflock",
    +    }
    +  ]
    +}

    """

    @Test func gutterWidthShrinksFromBothToCompactToOff() {
        let both = DiffMetrics(.standard, scale: 1, lineNumbers: .both)
        let compact = DiffMetrics(.standard, scale: 1, lineNumbers: .compact)
        let off = DiffMetrics(.standard, scale: 1, lineNumbers: .off)

        #expect(off.gutterWidth(digits: 3) == 0)
        #expect(off.gutterWidth(digits: 3) < compact.gutterWidth(digits: 3))
        #expect(compact.gutterWidth(digits: 3) < both.gutterWidth(digits: 3))

        let rowWidth: CGFloat = 402
        #expect(off.codeWidth(inRow: rowWidth, digits: 3) > compact.codeWidth(inRow: rowWidth, digits: 3))
        #expect(compact.codeWidth(inRow: rowWidth, digits: 3) > both.codeWidth(inRow: rowWidth, digits: 3))
    }

    @Test func compactGutterLeavesMostOfAPhoneRowForCode() {
        let rowWidth: CGFloat = 402
        let normal = DiffMetrics(.standard, scale: 1, lineNumbers: .compact)
        let normalShare = normal.codeWidth(inRow: rowWidth, digits: 3) / rowWidth
        #expect(normalShare > 0.87, "compact gutter leaves \(Int(normalShare * 100))% of a 402 pt phone row at default")

        let compact = DiffMetrics(.standard, scale: 23.0 / 17.0, lineNumbers: .compact)
        let share = compact.codeWidth(inRow: rowWidth, digits: 3) / rowWidth
        #expect(share > 0.84, "compact gutter leaves \(Int(share * 100))% of a 402 pt phone row for code at XXXL")
    }

    @Test func codeTextAndSignSeparateDiffMarkersFromIndentation() {
        let document = DiffDocument(data: Data(Self.indentedJSONDiff.utf8))
        let line = document.lines[8]
        #expect(document.sign(of: line) == "+")
        #expect(document.codeText(of: line) == #"          "arn:example:storage:::demo-terraform-state/*.tflock","#)
        #expect(document.codeIndentColumns(of: line) == 10)
    }

    @Test func wrappedIndentedLineMovesIndentToParagraphStyleSoFirstLineIsNeverBlank() throws {
        let document = DiffDocument(data: Data(Self.indentedJSONDiff.utf8))
        let metrics = DiffMetrics(.standard, scale: 23.0 / 17.0, lineNumbers: .compact)
        let wrap = DiffWrap(metrics: metrics, width: metrics.codeWidth(inRow: 402, digits: document.lineNumberDigits))
        let attributed = wrap.text(line: 8, piece: 0, of: document)

        #expect(attributed.string.hasPrefix(#""arn:example:storage:"#), "leading spaces are moved out of the text")
        let style = try #require(attributed.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        #expect(style.firstLineHeadIndent > 0, "visual indentation is preserved via firstLineHeadIndent")
        #expect(style.firstLineHeadIndent <= wrap.width / 3 + metrics.columnWidth)
        #expect(style.headIndent <= wrap.width / 4 + metrics.columnWidth)
    }

    @Test func fontPresetsMapToDistinctReadableSizes() {
        #expect(DiffFontPreset.compact.size == 10)
        #expect(DiffFontPreset.standard.size == DesignTokens.codeFontSize)
        #expect(DiffFontPreset.large.size == 15)
        #expect(DiffFontPreset.allCases.allSatisfy { DiffFont.sizes.contains($0.size) })
    }

    @Test func wrapLinesPreferencePersistsAcrossSessions() {
        let settings = InMemoryKeyValueStore()
        let client = PRViewerClient(access: .offline, transport: UnexpectedTransport())
        let model = PRsModel(client: client, storage: .inMemory(settings: settings), network: PRNetwork(isOnline: true))
        let ref = PullRequestRef(repo: "acme/web", number: 42)

        let session = model.session(for: ref)
        #expect(session.longLines.wraps)
        session.setWrapsLongLines(false)
        #expect(!session.longLines.wraps)

        let relaunched = PRsModel(client: client, storage: .inMemory(settings: settings), network: PRNetwork(isOnline: true))
        #expect(!relaunched.session(for: ref).longLines.wraps)

        relaunched.session(for: ref).setWrapsLongLines(true)
        #expect(model.session(for: ref).longLines.wraps)
    }
}
