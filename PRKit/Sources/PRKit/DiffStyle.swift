import PRKitCore
import PRKitDesign
import SwiftUI
#if os(iOS)
    import UIKit
#else
    import AppKit
#endif

/// The diff's colours and fixed measures, the same on the phone's table and the Mac's (`Phone/`, `Mac/`). What follows
/// the font is `DiffMetrics`.
enum DiffStyle {
    static let threadInset: CGFloat = 8
    /// Under the diff's last row, and under a card brought into view: generous room for the floating key-line stepper
    /// and panel button so controls never crowd or obscure the final lines of code.
    static let controlsClearance: CGFloat = 88
    static let lineInset: CGFloat = 4
    static let lineNumberInnerGap: CGFloat = Space.xs
    static let lineNumberGap: CGFloat = 6
    static let signGap: CGFloat = Space.xxs
    static let selectedLine = PlatformColor.systemOrange.withAlphaComponent(0.22)
    #if os(iOS)
        /// The file header's fill. Pinned with the bars gone, the header reaches up through the status bar with it, so it
        /// starts at the screen's top edge with its content below the clock (jai/prhub#212).
        static let fileHeaderBackground = UIColor.secondarySystemBackground
        /// The key lines strip's fill where it reaches up behind the clock: `ground-card`, the strip's own.
        static let stripBackground = UIColor.secondarySystemGroupedBackground
    #endif
    /// A key line's marks that are not words: its number cell's edge, the bar down its note, and the strip's square and
    /// ring. The host's accent, as the open PR's card edge is (DESIGN.md, A key line). Words never take it: small
    /// words in it, or white on it, read at 3.3:1 in light.
    static let keyLineMark = PlatformColor(named: "AccentColor") ?? .systemOrange
    /// How much of the accent a key line's number cell takes over its row's ground.
    static let keyLineCellTint: CGFloat = 0.25
    /// A key line's number cell: the accent, tinted, so its numbers in ink read at 7:1 or more on any row, light or dark.
    static let keyLineCell = keyLineMark.withAlphaComponent(keyLineCellTint)
    #if os(iOS)
        /// A key line's numbers on its cell: the diff's ink (`Color.ink`), bold.
        static let keyLineNumber = UIColor.label
    #else
        /// A key line's numbers on its cell: the diff's ink (`Color.ink`), bold.
        static let keyLineNumber = NSColor.labelColor
    #endif
    /// The bar down a key line's note, from the cell's leading edge: the card edge's width.
    static let keyLineEdgeWidth = PRStyle.accentStripeWidth

    /// The number cell's font: the line's numbers, bold, in whatever font the diff uses.
    @MainActor
    static func keyLineNumberFont(_ font: PlatformFont) -> PlatformFont {
        #if os(iOS)
            font.fontDescriptor.withSymbolicTraits(.traitBold).map { UIFont(descriptor: $0, size: font.pointSize) } ?? font
        #else
            NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
        #endif
    }

    /// How far a line's number cell reaches from the leading edge: through its numbers to halfway into the gap before
    /// the sign, and at least the card edge's width where numbers are off.
    static func keyLineCellWidth(signX: CGFloat) -> CGFloat {
        max(signX - lineNumberGap / 2, keyLineEdgeWidth)
    }

    static func signColor(_ kind: DiffDocument.Kind) -> PlatformColor {
        switch kind {
        case .added: return .systemGreen
        case .removed: return .systemRed
        case .hunk, .file, .meta, .context:
            #if os(iOS)
                return .secondaryLabel
            #else
                return .secondaryLabelColor
            #endif
        }
    }

    static func background(_ kind: DiffDocument.Kind) -> PlatformColor {
        switch kind {
        case .added: .systemGreen.withAlphaComponent(0.15)
        case .removed: .systemRed.withAlphaComponent(0.15)
        case .hunk: .systemBlue.withAlphaComponent(0.10)
        case .file, .meta, .context: .clear
        }
    }

    /// Splits a repository-relative file path into a dimmed directory prefix (including trailing `/`) and spotlighted
    /// filename, e.g. `"src/checkout/CheckoutError.tsx"` → `("src/checkout/", "CheckoutError.tsx")`.
    static func splitPath(_ path: String) -> (directory: String, fileName: String) {
        guard let slash = path.lastIndex(of: "/") else {
            return ("", path)
        }
        let after = path.index(after: slash)
        return (String(path[..<after]), String(path[after...]))
    }

    /// Styled file path with a dimmed directory prefix and crisp primary filename for UIKit/AppKit diff headers.
    static func attributedHeaderPath(
        _ path: String, regularFont: PlatformFont, boldFont: PlatformFont
    ) -> NSAttributedString {
        let parts = splitPath(path)
        let result = NSMutableAttributedString()
        #if os(iOS)
            let dimColor = UIColor.secondaryLabel
            let brightColor = UIColor.label
        #else
            let dimColor = NSColor.secondaryLabelColor
            let brightColor = NSColor.labelColor
        #endif
        if !parts.directory.isEmpty {
            result.append(NSAttributedString(
                string: parts.directory,
                attributes: [.font: regularFont, .foregroundColor: dimColor]
            ))
        }
        result.append(NSAttributedString(
            string: parts.fileName,
            attributes: [.font: boldFont, .foregroundColor: brightColor]
        ))
        return result
    }
}

/// The diff's measures at a font and text size: the code, the file header one step bigger, and a header row that holds
/// a 44 pt viewed mark on the phone.
struct DiffMetrics {
    /// Apple's smallest tap target.
    static let minimumTapTarget: CGFloat = 44
    static let rowPadding: CGFloat = 2
    private static let headerPadding = Space.sm

    let font: DiffFont
    let scale: CGFloat
    let lineNumbers: DiffLineNumbers
    let code: PlatformFont
    let headerPath: PlatformFont
    let headerChange: PlatformFont
    let rowHeight: CGFloat
    let fileHeaderHeight: CGFloat
    /// One character of the code.
    let columnWidth: CGFloat
    let viewedSymbolSize: CGFloat
    let viewedTarget: CGFloat
    let chevronSymbolSize: CGFloat

    /// `scale` is the text size's: Dynamic Type's on the phone, View → Make Text Bigger's on the Mac.
    init(_ font: DiffFont, scale: CGFloat, lineNumbers: DiffLineNumbers = .standard) {
        self.font = font
        self.scale = scale
        self.lineNumbers = lineNumbers
        let (codeSize, headerSize) = Self.pointSizes(font, scale: scale)
        code = font.platformFont(points: codeSize)
        headerPath = font.platformFont(points: headerSize, isBold: true)
        headerChange = .monospacedDigitSystemFont(ofSize: codeSize, weight: .medium)
        rowHeight = ceil(code.diffLineHeight) + Self.rowPadding
        #if os(iOS)
            viewedTarget = max(Self.minimumTapTarget, ceil(headerPath.diffLineHeight) + Self.headerPadding * 2)
        #else
            viewedTarget = ceil(headerPath.diffLineHeight) + Self.headerPadding * 2
        #endif
        fileHeaderHeight = viewedTarget
        columnWidth = ("M" as NSString).size(withAttributes: [.font: code]).width
        viewedSymbolSize = (headerSize * 1.05).rounded()
        chevronSymbolSize = (headerSize * 0.8).rounded()
    }

    /// The code's size and the file header's at the text size `scale`: the header a step bigger than the code.
    static func pointSizes(_ font: DiffFont, scale: CGFloat) -> (code: CGFloat, header: CGFloat) {
        (font.size * scale, (font.size + DiffFont.headingStep) * scale)
    }

    func lineNumberWidth(digits: Int) -> CGFloat {
        ceil(CGFloat(digits) * columnWidth) + Space.xs
    }

    /// Width of the single-character `+`/`-` diff marker column.
    var signWidth: CGFloat {
        ceil(columnWidth)
    }

    /// Width of the line-number columns plus trailing gap, according to `lineNumbers`.
    func gutterWidth(digits: Int) -> CGFloat {
        switch lineNumbers {
        case .off: 0
        case .compact: lineNumberWidth(digits: digits) + DiffStyle.lineNumberGap
        case .both: lineNumberWidth(digits: digits) * 2 + DiffStyle.lineNumberInnerGap + DiffStyle.lineNumberGap
        }
    }

    /// Horizontal origin of the `+`/`-` sign column.
    func signX(digits: Int) -> CGFloat {
        DiffStyle.lineInset + gutterWidth(digits: digits)
    }

    /// Horizontal origin of the code text column.
    func codeX(digits: Int) -> CGFloat {
        signX(digits: digits) + signWidth + DiffStyle.signGap
    }

    /// The code's room in a row `rowWidth` wide: what the line numbers, sign marker and insets leave.
    func codeWidth(inRow rowWidth: CGFloat, digits: Int) -> CGFloat {
        max(0, rowWidth - codeX(digits: digits) - DiffStyle.lineInset)
    }

    /// The file header's path for `text` in `width`: the header's size when it fits, else smaller, down to the code's
    /// size (a heading is never smaller than what it heads). A path still too long is cut from the front.
    func headerPath(fitting text: String, in width: CGFloat) -> PlatformFont {
        var fitted = headerPath
        while fitted.pointSize > code.pointSize,
              (text as NSString).size(withAttributes: [.font: fitted]).width > width
        {
            fitted = font.platformFont(points: max(fitted.pointSize - 1, code.pointSize), isBold: true)
        }
        return fitted
    }

    /// Styled file header path fitted to `width`, dimming the directory prefix while spotlighting the filename.
    func attributedHeaderPath(fitting text: String, in width: CGFloat) -> NSAttributedString {
        let boldFont = headerPath(fitting: text, in: width)
        let regularFont = font.platformFont(points: boldFont.pointSize, isBold: false)
        return DiffStyle.attributedHeaderPath(text, regularFont: regularFont, boldFont: boldFont)
    }

    #if os(iOS)
        init(_ font: DiffFont, traits: UITraitCollection, lineNumbers: DiffLineNumbers = .standard) {
            self.init(font, scale: Self.textScale(traits), lineNumbers: lineNumbers)
        }

        /// Dynamic Type's scale for body text at `traits`' text size: 1 at the default, Large.
        static func textScale(_ traits: UITraitCollection) -> CGFloat {
            let reference: CGFloat = 100
            return UIFontMetrics.default.scaledValue(for: reference, compatibleWith: traits) / reference
        }
    #else
        init(_ font: DiffFont, lineNumbers: DiffLineNumbers = .standard) {
            self.init(font, scale: MacTextSize.codeScale, lineNumbers: lineNumbers)
        }
    #endif
}

/// Long lines wrapped in the code's room: at a word's end where the line has words, and wherever the row ends where it
/// has hardly a space (minified code). The rows that follow the first are set in past the line's own indentation, so a
/// wrapped line still reads as one line and the file's shape stays.
struct DiffWrap {
    /// How far past the code's own start a wrapped line's later rows begin, in columns.
    private static let hangingColumns = 2
    /// The rows shown of a line that opens cut (`DiffRows.cut`), over "Show full line". A file saved as one line is
    /// changed as two, the old and the new: twenty rows each and their two buttons are one phone screen, so the next
    /// file is a swipe away. On a wider screen the line's first piece ends before twenty rows do.
    static let shownRows = 20
    /// A room no line is too long for: a row drawn before its table has a width.
    static let unbounded: CGFloat = 1_000_000

    let metrics: DiffMetrics
    /// The code's room: `DiffMetrics.codeWidth(inRow:digits:)`.
    let width: CGFloat

    /// Whole characters that fit across.
    var columns: Int {
        max(1, Int(width / metrics.columnWidth))
    }

    /// A piece that needs no measuring: short enough for one row whatever it holds, a column kept spare.
    func isOneRow(line index: Int, piece: Int, of document: DiffDocument) -> Bool {
        document.byteCount(ofLine: index, piece: piece) < columns && document.isPlain(line: index, piece: piece)
    }

    /// About how many rows a piece wraps to, from its bytes alone: the table's guess until the piece is on screen.
    func estimatedRows(line index: Int, piece: Int, of document: DiffDocument) -> Int {
        let bytes = document.byteCount(ofLine: index, piece: piece)
        return max(1, (bytes + columns - 1) / columns)
    }

    func height(rows: Int) -> CGFloat {
        CGFloat(rows) * (metrics.rowHeight - DiffMetrics.rowPadding) + DiffMetrics.rowPadding
    }

    /// The row's height for text that measures `textHeight`: never less than a row of code.
    func height(fitting textHeight: CGFloat) -> CGFloat {
        max(metrics.rowHeight, ceil(textHeight) + DiffMetrics.rowPadding)
    }

    /// A piece as drawn. On piece 0 of a code line, leading indentation is applied via `firstLineHeadIndent` (capped on
    /// narrow screens) and stripped from the text so word wrapping never breaks after leading whitespace onto a blank
    /// first line. Later pieces start set in at `headIndent`, as wrapped rows do.
    func text(line index: Int, piece: Int, of document: DiffDocument) -> NSAttributedString {
        let line = document.lines[index]
        let isCode = line.kind == .added || line.kind == .removed || line.kind == .context
        let indentCols = isCode ? document.codeIndentColumns(of: line) : 0
        // Continuation lines stay within a quarter of the room; line 1 allows up to a third so nesting hierarchy holds.
        let hanging = isCode ? min(indentCols + Self.hangingColumns, columns / 4) : 0
        let firstIndent = isCode ? min(indentCols, columns / 3) : 0
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = document.isMinified(line: index, piece: piece) ? .byCharWrapping : .byWordWrapping
        style.headIndent = CGFloat(hanging) * metrics.columnWidth
        style.firstLineHeadIndent = piece == 0
            ? CGFloat(firstIndent) * metrics.columnWidth
            : style.headIndent
        style.tabStops = []
        style.defaultTabInterval = CGFloat(DiffDocument.tabColumns) * metrics.columnWidth
        let raw = document.codeText(ofLine: index, piece: piece)
        let content = piece == 0 && isCode ? Self.strippingLeadingIndent(raw) : raw
        return NSAttributedString(
            string: content,
            attributes: [.font: metrics.code, .paragraphStyle: style, .foregroundColor: PlatformColor.diffCode]
        )
    }

    static func strippingLeadingIndent(_ text: String) -> String {
        String(text.drop { $0 == " " || $0 == "\t" })
    }

    /// A row's height, no more than `shownRows` of it for a line shown cut: as tall as that many rows of text are
    /// drawn, so the text fills its row and the numbers stay beside its first.
    func height(_ height: CGFloat, isCut: Bool) -> CGFloat {
        isCut ? min(height, self.height(fitting: CGFloat(Self.shownRows) * metrics.code.diffLineHeight)) : height
    }

    /// How `text` breaks, for the label that draws it: a label's own setting is what it follows.
    static func lineBreakMode(of text: NSAttributedString) -> NSLineBreakMode {
        guard text.length > 0,
              let style = text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        else {
            return .byWordWrapping
        }
        return style.lineBreakMode
    }

    static let lessTitle = "Show less"

    /// "Show full line (54 KB)", under the start of a very long line.
    static func restTitle(_ line: DiffDocument.Line) -> String {
        "Show full line (\(line.length.formatted(.byteCount(style: .file))))"
    }
}

extension PlatformColor {
    /// Code's own colour, set on wrapped text because an attributed string doesn't take its label's.
    static var diffCode: PlatformColor {
        #if os(iOS)
            .label
        #else
            .labelColor
        #endif
    }
}

extension PlatformFont {
    /// One line's height, the same on UIKit and AppKit.
    var diffLineHeight: CGFloat {
        #if os(iOS)
            lineHeight
        #else
            ascender - descender + leading
        #endif
    }
}

/// What the table can ask for. It holds these, not the session, so it only ever sees a diff and rows.
struct DiffActions {
    /// Which files and threads Jai has folded: it lives in the session, so it outlasts a switch of page.
    let folds: FoldSet
    let setViewed: (Bool, String) -> Void
    /// Hosted cells don't inherit SwiftUI's environment, and a PR link in a thread must stay in the app.
    let openURL: OpenURLAction
    let text: (DiffDocument.Line) -> Binding<String>
    let replyText: (PullRequestDetail.Thread) -> Binding<String?>
    /// A line was picked to comment on, or nil to stop. The box itself is the screen's, above the keyboard.
    let compose: (Int?) -> Void
    let closeNote: () -> Void
    /// The noted key line's tick, read by the note itself so a tick made in the panel shows under the line too.
    let isReviewed: (PRKeyLines.Item) -> Bool
    let setReviewed: (PRKeyLines.Item, Bool) -> Void
    /// Ask AI about a key line; nil when Ask is off.
    let explain: ((PRKeyLines.Item) -> Void)?
    /// The reader scrolled down the code (true) or back up. The phone's bars go and come with it.
    let setBarsHidden: (Bool) -> Void
    let setKeyboardUp: (Bool) -> Void
    /// What a pending comment's card asks for: its words to change, Delete, and Try again after a refusal.
    let pending: PRPendingActions
    let reply: (PullRequestDetail.Thread, String) async throws -> Void
    let setResolved: (PullRequestDetail.Thread, Bool) async throws -> Void
    /// The file at the top of the screen, by index, as the reader scrolls.
    let showsFileOnTop: (Int) -> Void
    /// "Show full line" on a very long line, by its index in the document.
    var showWholeLine: (Int) -> Void = { _ in }
    /// A key line's words as a comment of the review: whether it has one, and the press that opens its box.
    var keyLineDraft = PRKeyLineDraftActions()
    /// The lines the diff leaves out (`DiffGaps.swift`).
    var hidden = DiffHiddenActions()
    /// Saved scroll anchor restored when a diff remounts across fold/unfold transitions.
    var initialScrollAnchor: () -> DiffScrollAnchor? = { nil }
    /// Records the live top visible row & offset as the reader scrolls.
    var recordScrollAnchor: (DiffScrollAnchor) -> Void = { _ in }
}

/// What the rows of the lines a diff leaves out ask for, and a file's "Show whole file".
struct DiffHiddenActions {
    /// "Show N hidden lines" on a gap, and "Show less" under its lines.
    var toggle: (DiffRows.Gap) -> Void = { _ in }
    /// "Show N more lines", in a long gap.
    var showAll: (DiffRows.Gap) -> Void = { _ in }
    /// "Try again", where a file's text could not be read.
    var retry: (DiffRows.Gap) -> Void = { _ in }
    /// "Show whole file", on or off, by the file's path.
    var setWholeFile: (Bool, String) -> Void = { _, _ in }
}
