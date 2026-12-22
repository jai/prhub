import PRKitDesign
import SwiftUI
#if os(iOS)
    import UIKit
#endif

/// Read-only text with the platform's range-selection gestures. On iOS the entire paragraph belongs to one native
/// text input, so a selection handle can cross a visual line break. The Mac already has range selection in Text.
struct PRSelectableText: View {
    let words: String
    var color: Color = .primary
    var lineSpacing: CGFloat = 0
    @Environment(\.font) private var font
    @Environment(\.multilineTextAlignment) private var alignment
    #if os(iOS)
        @Environment(\.fontResolutionContext) private var fontContext
        @Environment(\.layoutDirection) private var layoutDirection
    #endif

    init(_ words: String, color: Color = .primary, lineSpacing: CGFloat = 0) {
        self.words = words
        self.color = color
        self.lineSpacing = lineSpacing
    }

    var body: some View {
        #if os(iOS)
            let resolvedFont = (font ?? .appFootnote).resolve(in: fontContext).ctFont as UIFont
            let baseline = resolvedFont.ascender
            NativeText(words: words, font: resolvedFont, color: UIColor(color), lineSpacing: lineSpacing,
                       alignment: textAlignment)
                .alignmentGuide(.firstTextBaseline) { _ in baseline }
        #else
            Text(verbatim: words)
                .foregroundStyle(color)
                .lineSpacing(lineSpacing)
                .textSelection(.enabled)
        #endif
    }

    #if os(iOS)
        private var textAlignment: NSTextAlignment {
            switch alignment {
            case .center: .center
            case .leading: layoutDirection == .rightToLeft ? .right : .left
            case .trailing: layoutDirection == .rightToLeft ? .left : .right
            @unknown default: .natural
            }
        }
    #endif
}

#if os(iOS)
    private struct NativeText: UIViewRepresentable {
        let words: String
        let font: UIFont
        let color: UIColor
        let lineSpacing: CGFloat
        let alignment: NSTextAlignment

        final class Coordinator {
            var appliedContent: NSAttributedString?
        }

        func makeCoordinator() -> Coordinator {
            Coordinator()
        }

        func makeUIView(context: Context) -> UITextView {
            let view = UITextView()
            view.isEditable = false
            view.isSelectable = true
            view.isScrollEnabled = false
            view.backgroundColor = .clear
            view.tintColor = UIColor(Color.accentColor)
            view.clipsToBounds = false
            view.textContainerInset = .zero
            view.textContainer.lineFragmentPadding = 0
            updateUIView(view, context: context)
            return view
        }

        func updateUIView(_ view: UITextView, context: Context) {
            let style = NSMutableParagraphStyle()
            style.alignment = alignment
            style.lineSpacing = lineSpacing
            let content = NSAttributedString(string: words, attributes: [
                .font: font, .foregroundColor: color, .paragraphStyle: style,
            ])
            // Compare what we last applied, since TextKit can substitute fonts in its own attributed text.
            let sameWords = (view.text ?? "").utf16.elementsEqual(words.utf16)
            guard context.coordinator.appliedContent != content || !sameWords else { return }
            context.coordinator.appliedContent = content
            if sameWords {
                // Changes to appearance must leave the native selection in place.
                if !words.isEmpty {
                    let range = NSRange(location: 0, length: view.textStorage.length)
                    let attributes = content.attributes(at: 0, effectiveRange: nil)
                    view.textStorage.setAttributes(attributes, range: range)
                }
            } else {
                view.attributedText = content
            }
            view.invalidateIntrinsicContentSize()
        }

        func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context _: Context) -> CGSize? {
            guard !words.isEmpty else { return .zero }
            let naturalWidth = ceil(uiView.attributedText.size().width)
            let width = min(proposal.width ?? naturalWidth, naturalWidth)
            guard width > 0 else { return .zero }
            let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
            return CGSize(width: width, height: ceil(fitted.height))
        }
    }
#endif
