import PRKitCore
import PRKitDesign
import SwiftUI
#if os(iOS)
    import UIKit
#endif

/// Settings' "Diff font": a live preview of a few diff lines drawn by the diff itself, the size, and every face, each
/// name in its own face. One view for every app that embeds PRKit: put it in the app's Settings page, among its
/// `PRPageBlock`s.
public struct DiffFontSection: View {
    @AppStorage(diffFontIn: nil) private var diffFont
    @AppStorage(diffLineNumbersIn: nil) private var diffLineNumbers
    @AppStorage(PRSession.scrollsLongLinesKey) private var scrollsLongLines = false

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            let previewShape = RoundedRectangle(cornerRadius: PRStyle.cardRadius, style: .continuous)
            PRSectionTitle("Diff display")
            DiffFontPreview(font: diffFont, lineNumbers: diffLineNumbers, wraps: !scrollsLongLines)
                .background(Color.groundCard)
                .clipShape(previewShape)
                .overlay {
                    previewShape
                        .strokeBorder(Color.line, lineWidth: PRStyle.hairline)
                        .allowsHitTesting(false)
                }
                .padding(.horizontal, Space.lg)
            PRPageBlock(note: "Code in diffs and comments. It grows with your text size; a file's name is a step bigger.") {
                wrapLine
                lineNumbersLine
                sizeLine
                faces
            }
        }
        .padding(.top, Space.lg)
    }

    private var wrapLine: some View {
        Toggle("Wrap lines", isOn: wrapsBinding)
            .font(.appFootnote)
            .accessibilityIdentifier("diff-settings-wrap-lines")
    }

    private var lineNumbersLine: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text("Line numbers")
                .font(.appFootnote)
                .foregroundStyle(Color.ink)
            Picker("Line numbers", selection: lineNumbersBinding) {
                ForEach(DiffLineNumbers.allCases) { mode in
                    Text(mode.name).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier("diff-settings-line-numbers")
        }
    }

    /// The size, with a smaller and a bigger button.
    private var sizeLine: some View {
        HStack(spacing: Space.sm) {
            PRValueLine("Size", value: "\(Int(diffFont.size)) pt")
                .contentTransition(.numericText())
            sizeButton("Smaller", icon: .smaller, step: -1)
            sizeButton("Bigger", icon: .bigger, step: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("diff-font-size")
    }

    private func sizeButton(_ label: String, icon: AppIcon, step: CGFloat) -> some View {
        let size = diffFont.size + step
        return Button(label, systemImage: icon.symbol) { sizeBinding.wrappedValue = size }
            .buttonStyle(PRButtonStyle(.secondary, iconOnly: true))
            .disabled(!DiffFont.sizes.contains(size))
    }

    private var faces: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(DiffFontFace.allCases) { face in
                faceRow(face)
            }
        }
    }

    private func faceRow(_ face: DiffFontFace) -> some View {
        let isChosen = face == diffFont.face
        return Button {
            faceBinding.wrappedValue = face
        } label: {
            HStack(spacing: Space.sm) {
                Text(face.name)
                    .diffFont(DiffFont(face: face, size: Font.baseSize(.footnote)))
                    .foregroundStyle(Color.ink)
                Spacer(minLength: 0)
                if isChosen {
                    Image(AppIcon.done)
                        .font(.appFootnote.weight(.semibold))
                        .foregroundStyle(.tint)
                        .transition(.opacity)
                }
            }
            .frame(minHeight: PRStyle.controlHeight)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
        .accessibilityIdentifier("diff-font-\(face.rawValue)")
    }

    private var sizeBinding: Binding<CGFloat> {
        Binding(
            get: { diffFont.size },
            set: { size in withAnimation(AppMotion.swap) { diffFont = diffFont.with(size: size) } }
        )
    }

    private var faceBinding: Binding<DiffFontFace> {
        Binding(
            get: { diffFont.face },
            set: { face in withAnimation(AppMotion.swap) { diffFont = diffFont.with(face: face) } }
        )
    }

    private var wrapsBinding: Binding<Bool> {
        Binding(
            get: { !scrollsLongLines },
            set: { wraps in withAnimation(AppMotion.swap) { scrollsLongLines = !wraps } }
        )
    }

    private var lineNumbersBinding: Binding<DiffLineNumbers> {
        Binding(
            get: { diffLineNumbers },
            set: { mode in withAnimation(AppMotion.swap) { diffLineNumbers = mode } }
        )
    }
}

/// A file's header and a few lines, drawn by the real diff table at `font`. Its viewed mark works, so the size of the
/// mark can be tried here.
struct DiffFontPreview: View {
    private static let sample = """
    diff --git a/Sources/Checkout/RetryButton.swift b/Sources/Checkout/RetryButton.swift
    --- a/Sources/Checkout/RetryButton.swift
    +++ b/Sources/Checkout/RetryButton.swift
    @@ -12,3 +12,4 @@ struct CheckoutView: View {
         var body: some View {
    -        Text("Payment failed")
    +        Text("Payment failed, try again")
    +        RetryButton(action: retry)
         }

    """
    private static let document = DiffDocument(data: Data(sample.utf8))
    private static let wrappedRows = DiffRows(document: document, threads: [])
    private static let scrolledRows = DiffRows(document: document, threads: [], longLines: .init(wraps: false))

    let font: DiffFont
    var lineNumbers: DiffLineNumbers = .standard
    var wraps = true
    @State private var viewed: Set<String> = []
    @State private var folds = FoldSet()
    #if os(iOS)
        @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #endif

    private var previewRows: DiffRows {
        wraps ? Self.wrappedRows : Self.scrolledRows
    }

    var body: some View {
        DiffTableView(
            document: Self.document, rows: previewRows, viewed: viewed, jump: nil, composing: nil, topInset: 0,
            font: font, lineNumbers: lineNumbers, onContent: {}, actions: actions
        )
        .frame(height: height)
        .scrollDisabled(true)
        .accessibilityIdentifier("diff-font-preview")
    }

    /// Tall enough for the header and every line, open or folded.
    private var height: CGFloat {
        #if os(iOS)
            let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
            let metrics = DiffMetrics(font, traits: traits, lineNumbers: lineNumbers)
        #else
            let metrics = DiffMetrics(font, lineNumbers: lineNumbers)
        #endif
        let lines = previewRows.files.first?.rows.count ?? 0
        return metrics.fileHeaderHeight + CGFloat(lines) * metrics.rowHeight + Space.sm
    }

    private var actions: DiffActions {
        DiffActions(
            folds: folds,
            setViewed: { isViewed, path in
                viewed = isViewed ? viewed.union([path]) : viewed.subtracting([path])
            },
            openURL: OpenURLAction { _ in .discarded },
            text: { _ in .constant("") },
            replyText: { _ in .constant(nil) },
            compose: { _ in },
            closeNote: {},
            isReviewed: { _ in false },
            setReviewed: { _, _ in },
            explain: nil,
            setBarsHidden: { _ in },
            setKeyboardUp: { _ in },
            pending: .none,
            reply: { _, _ in },
            setResolved: { _, _ in },
            showsFileOnTop: { _ in }
        )
    }
}

extension View {
    /// Code in the device's diff font (`DiffFont`), `step` points bigger, at the text size. A heading over code is
    /// `DiffFont.headingStep` bigger.
    func diffCodeFont(step: CGFloat = 0) -> some View {
        modifier(DiffFontModifier(explicit: nil, step: step))
    }

    /// `font` itself, at the text size: a face's name in Settings.
    func diffFont(_ font: DiffFont) -> some View {
        modifier(DiffFontModifier(explicit: font, step: 0))
    }
}

private struct DiffFontModifier: ViewModifier {
    let explicit: DiffFont?
    let step: CGFloat
    @AppStorage(diffFontIn: nil) private var stored
    #if os(iOS)
        @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #else
        @AppStorage(MacTextSize.key) private var macTextScale = MacTextSize.standard
    #endif

    func body(content: Content) -> some View {
        let font = explicit ?? stored
        #if os(iOS)
            let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
            let scale = DiffMetrics.textScale(traits)
        #else
            let scale = MacTextSize.codeScale
        #endif
        return content.font(Font(font.platformFont(points: (font.size + step) * scale) as CTFont))
    }
}
