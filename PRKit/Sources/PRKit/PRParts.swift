import PRKitCore
import PRKitDesign
import SwiftUI
#if os(iOS)
    import UIKit
#endif

extension View {
    /// Keep the phone's tap and long-press actions on the same surfaces as before.
    @ViewBuilder func macTextSelection() -> some View {
        #if os(macOS)
            textSelection(.enabled)
        #else
            self
        #endif
    }

    package func sidebarSurface(dividerEdge: Alignment = .trailing) -> some View {
        background {
            Color.groundPage
                .ignoresSafeArea()
        }
        .overlay(alignment: dividerEdge) {
            HStack(spacing: 0) {
                if dividerEdge == .trailing {
                    Spacer(minLength: 0)
                }
                Divider()
                if dividerEdge == .leading {
                    Spacer(minLength: 0)
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// The rounded box every comment and section sits in. Shape the fill without clipping its contents:
    /// iPad SwiftUI text selection handles cannot cross wrapped rows inside a clipped ancestor (#184).
    public func prCard() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.groundCard, in: .rect(cornerRadius: PRStyle.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: PRStyle.cardRadius, style: .continuous)
                    .strokeBorder(Color.line, lineWidth: PRStyle.hairline)
            )
    }
}

/// A Button's label cannot select text. Let macOS handle selection on the words and activate the row
/// on a single click, retaining its button role and keyboard activation.
struct PRSelectableAction<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    #if os(macOS)
        @State private var clicks = PRRowClickObserver.RowView()
    #endif

    var body: some View {
        #if os(macOS)
            label()
                .textSelection(.enabled)
                .simultaneousGesture(TapGesture().onEnded { clicks.tap() })
                .background {
                    PRRowClickObserver(view: clicks, action: action)
                        .accessibilityHidden(true)
                }
                // Use a real button for the accessibility tree. Adding the button trait alone
                // can still expose this row as a group on macOS.
                .accessibilityRepresentation {
                    Button(action: action, label: label)
                }
        #else
            Button(action: action, label: label)
        #endif
    }
}

/// Fold the card's changing section without clipping the card's resting selectable text.
extension AnyTransition {
    static var cardFold: AnyTransition {
        .modifier(active: PRCardFoldReveal(progress: 0), identity: PRCardFoldReveal(progress: 1))
    }
}

nonisolated struct PRCardFoldReveal: ViewModifier, Animatable {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    @MainActor func body(content: Content) -> some View {
        if progress >= 1 {
            content
        } else {
            let visible = max(0, progress)
            // The card's layout grows or shrinks as the section fades. Reveal only the part it has room for.
            content
                .opacity(visible)
                .mask(alignment: .top) {
                    Rectangle().scaleEffect(x: 1, y: visible, anchor: .top)
                }
        }
    }
}

public extension View {
    /// A field to type in, on every screen: words 12 by 8 from its edge on the fill, in a control's corner, ringed in
    /// the accent while it has focus. The system's rounded border reads as stock.
    func prField(isFocused: Bool) -> some View {
        padding(.horizontal, PRStyle.inset)
            .padding(.vertical, Space.sm)
            .background(Color.groundFill, in: .rect(cornerRadius: PRStyle.controlRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: PRStyle.controlRadius, style: .continuous)
                    .strokeBorder(isFocused ? Color.accentColor : .clear, lineWidth: PRStyle.focusRing)
            )
            .animation(AppMotion.press, value: isFocused)
    }
}

/// A button on a PR's screens. The system's `.bordered` is a capsule on iOS 26, so these are drawn here. `.tint` colours
/// primary and secondary. An icon and words sit as `.iconText` draws them, so no caller sets a label style; the stock
/// label leaves a wide gap between them on iOS 26.
public struct PRButtonStyle: ButtonStyle {
    public enum Kind {
        /// `primary`: the one solid accent CTA. `tinted`: calm tinted surface with semantic hairline (Merge, Approve,
        /// Request changes). `neutral`: quiet outlined surface with primary ink (Comment). `chosen`: standing choice
        /// (your submitted review in `PRReviewBar`). `secondary`: muted control on `groundFill`. `plain`: quiet text.
        case primary, secondary, tinted, neutral, chosen, plain
    }

    public let kind: Kind
    /// Words from the button's sides: `PRStyle.inset`, or `PRStyle.barButtonInset` in a bar of equal buttons.
    public let inset: CGFloat
    /// The icon alone; its words stay the accessibility label.
    public let iconOnly: Bool
    /// Full 44 pt HIG touch height for a screen's primary CTA (`Review changes`).
    public let prominent: Bool
    private let hitShape: PRButtonHitShape
    @Environment(\.isEnabled) private var isEnabled

    public init(
        _ kind: Kind, inset: CGFloat = PRStyle.inset, iconOnly: Bool = false, prominent: Bool = false,
        horizontalHitOutset: CGFloat = 6
    ) {
        self.kind = kind
        self.inset = inset
        self.iconOnly = iconOnly
        self.prominent = prominent
        hitShape = PRButtonHitShape(horizontalOutset: horizontalHitOutset)
    }

    public func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: PRStyle.controlRadius, style: .continuous)
        return Group {
            if iconOnly {
                configuration.label.labelStyle(.iconOnly)
            } else {
                configuration.label.labelStyle(.iconText)
            }
        }
        .font(.appFootnote.weight(.semibold))
        .foregroundStyle(foreground)
        .padding(.horizontal, inset)
        .frame(minHeight: prominent ? PRStyle.primaryControlHeight : PRStyle.controlHeight)
        .background(background, in: shape)
        .overlay {
            if let border = borderStyle {
                shape
                    .strokeBorder(border.style, lineWidth: border.width)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(hitShape)
        .opacity(isEnabled ? (configuration.isPressed ? PRStyle.pressedOpacity : 1) : PRStyle.disabledOpacity)
        .animation(AppMotion.press, value: configuration.isPressed)
    }

    private var foreground: AnyShapeStyle {
        switch kind {
        case .primary: AnyShapeStyle(Color.onAccent)
        case .secondary, .tinted, .chosen: AnyShapeStyle(.tint)
        case .neutral: AnyShapeStyle(Color.ink)
        case .plain: AnyShapeStyle(.secondary)
        }
    }

    private var background: AnyShapeStyle {
        switch kind {
        case .primary: AnyShapeStyle(.tint)
        case .secondary, .neutral: AnyShapeStyle(Color.groundFill)
        case .tinted, .chosen: AnyShapeStyle(.tint.opacity(PRStyle.toneGroundOpacity))
        case .plain: AnyShapeStyle(.clear)
        }
    }

    private var borderStyle: (style: AnyShapeStyle, width: CGFloat)? {
        switch kind {
        case .primary, .plain: nil
        case .secondary, .neutral: (AnyShapeStyle(Color.line), PRStyle.hairline)
        case .tinted: (AnyShapeStyle(.tint.opacity(PRStyle.tintBorderOpacity)), PRStyle.hairline)
        case .chosen: (AnyShapeStyle(.tint.opacity(PRStyle.tintBorderOpacity)), PRStyle.focusRing)
        }
    }
}

private struct PRButtonHitShape: Shape {
    let horizontalOutset: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(rect.insetBy(dx: -horizontalOutset, dy: -6))
    }
}

/// A real hit target in the gap prevents the system from choosing a nearby review action for that touch. It takes the
/// row's full height, so buttons grown by larger text leave no unguarded strip above or below it.
struct PRControlGap: View {
    var body: some View {
        Color.clear
            .frame(width: Space.sm)
            .frame(minHeight: PRStyle.controlHeight, maxHeight: .infinity)
            .contentShape(PRButtonHitShape(horizontalOutset: 0))
            .onTapGesture {}
            .accessibilityHidden(true)
    }
}

/// What someone wrote on a PR: the one place its type is set.
public struct PRCommentText: View {
    public let text: String
    /// Given, the text's checkboxes can be tapped.
    public let onCheckbox: ((Int, Bool) -> Void)?
    /// See `MarkdownText.firstBlockInset`.
    public var firstBlockInset: CGFloat = 0

    public init(_ text: String, firstBlockInset: CGFloat = 0, onCheckbox: ((Int, Bool) -> Void)? = nil) {
        self.text = text
        self.firstBlockInset = firstBlockInset
        self.onCheckbox = onCheckbox
    }

    public var body: some View {
        MarkdownText(
            text, headingFont: .appFootnote.weight(.semibold), firstBlockInset: firstBlockInset, onCheckbox: onCheckbox
        )
        .font(.appFootnote)
        .lineSpacing(PRStyle.bodyLineSpacing)
    }
}

public struct PRAvatar: View {
    public let author: PullRequestDetail.Author?
    // Grows with the text beside it, so its initial is never clipped at a large text size.
    #if os(macOS)
        private var size: CGFloat {
            20 * MacTextSize.layoutScale
        }
    #else
        @ScaledMetric(relativeTo: .caption2) private var size: CGFloat = 20
    #endif

    public init(author: PullRequestDetail.Author?) {
        self.author = author
    }

    @Environment(\.avatarPictures) private var pictures

    public var body: some View {
        Group {
            if let picture = author?.avatarUrl.flatMap({ pictures[$0] }) {
                picture.resizable().scaledToFill()
            } else {
                AsyncImage(url: author?.avatarUrl.flatMap(URL.init(string:))) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Text((author?.login.prefix(1) ?? "?").uppercased())
                        .font(.appCaption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.groundFill)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
    }
}

/// Who said it and when, the same on every comment.
public struct PRAuthorLine: View {
    public let author: PullRequestDetail.Author?
    public let date: Date?

    public var body: some View {
        HStack(spacing: Space.sm) {
            PRAvatar(author: author)
            Text(author?.login ?? "ghost")
                .font(.appFootnote.weight(.semibold))
                .lineLimit(1)
            if let date {
                Text(date.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated)))
                    .font(.appCaption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

public struct PRChevron: View {
    public let isCollapsed: Bool

    public var body: some View {
        Image(AppIcon.fold)
            .font(.appCaption.weight(.semibold))
            .foregroundStyle(.secondary)
            .rotationEffect(.degrees(isCollapsed ? -90 : 0))
    }
}

/// Where a comment is written, always in place: under the line, in the thread, or under the button that opened it. A
/// refusal shows GitHub's reason here, and the words stay in the box.
public extension Binding where Value == String? {
    /// For a box open while this has a value. SwiftUI's `Binding(_:)` unwrapping one force-unwraps it, and Cancel clearing
    /// the value while the box is still leaving crashes on that. A write as it leaves doesn't open it again.
    var whileOpen: Binding<String> {
        Binding<String> { wrappedValue ?? "" } set: { text in
            if wrappedValue != nil {
                wrappedValue = text
            }
        }
    }
}

public struct InlineComposer: View {
    /// A second way to send the same words, beside the main button.
    public struct Alternate {
        public let title: String
        public let send: (String) async throws -> Void
    }

    /// The session's, so the words outlast this box: a scroll or a reload can take the box, never what is in it.
    @Binding public var text: String
    public let placeholder: String
    public let buttonTitle: String
    public var context: String?
    public var needsText = true
    var sendAtLeading = false
    public var lines = 3 ... 10
    /// Reviews reserve space for the buttons below their scrolling editor.
    var reviewHeight: CGFloat?
    /// The host's focus for the field, when the host puts the keyboard away itself (the PR page's review box,
    /// jai/prhub#230); otherwise the box's own.
    var focus: FocusState<Bool>.Binding?
    public var alternate: Alternate?
    /// Takes the words to the PR's AI agent instead.
    public var ask: ((String) -> Void)?
    public let send: (String) async throws -> Void
    public let cancel: () -> Void
    @FocusState private var ownFocus: Bool
    #if os(macOS)
        @State private var reviewFocused = false
        @State private var reviewComposing = false
    #else
        @State private var reviewLineHeight: CGFloat = 0
    #endif
    @State private var isSending = false
    @State private var failure: String?
    @State private var posted = 0
    @State private var controlsHeight: CGFloat = 0

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            if let context {
                Text(verbatim: context)
                    .macTextSelection()
                    .diffCodeFont()
                    .foregroundStyle(.secondary)
            }
            if let reviewHeight {
                reviewEditor(height: max(0, reviewHeight - controlsHeight - Space.sm))
            } else {
                field(lines: lines)
            }
            VStack(alignment: .leading, spacing: Space.sm) {
                if let failure {
                    Text(failure)
                        .font(.appFootnote)
                        .foregroundStyle(Color.toneBad)
                        .transition(.fold)
                }
                HStack(spacing: Space.sm) {
                    if sendAtLeading || ask != nil {
                        leadingButtons
                    }
                    Spacer()
                    trailingButtons
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { controlsHeight = $0 }
        }
        .sensoryFeedback(.success, trigger: posted)
        .onAppear { isFocused.wrappedValue = text.isEmpty }
    }

    private var isFocused: FocusState<Bool>.Binding {
        focus ?? $ownFocus
    }

    private func field(lines: ClosedRange<Int>) -> some View {
        TextField(placeholder, text: $text, axis: .vertical)
            .font(.appFootnote)
            .lineSpacing(PRStyle.bodyLineSpacing)
            .lineLimit(lines)
            .focused(isFocused)
            .prField(isFocused: isFocused.wrappedValue)
            .accessibilityIdentifier("inline-composer-field")
    }

    private func reviewEditor(height: CGFloat) -> some View {
        let limit = max(0, height - 2 * Space.sm)
        #if os(macOS)
            return MacReviewEditor(
                text: $text, focused: $reviewFocused, composing: $reviewComposing,
                placeholder: placeholder, heightLimit: limit
            )
            .frame(maxWidth: .infinity)
            .overlay(alignment: .topLeading) {
                if text.isEmpty && !reviewComposing {
                    Text(placeholder)
                        .font(.appFootnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, PRStyle.reviewLinePadding)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .prField(isFocused: reviewFocused)
        #else
            return field(lines: reviewLines(fitting: limit))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .background(ReviewInputTraits())
                .fixedSize(horizontal: false, vertical: true)
                .background {
                    Text("M")
                        .font(.appFootnote)
                        .fixedSize()
                        .hidden()
                        .accessibilityHidden(true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { reviewLineHeight = $0 }
                }
        #endif
    }

    #if os(iOS)
        /// SwiftUI sets correction and capitalization, but only UIKit exposes smart punctuation and spacing.
        /// Find the text view inside this field's bounds, even when another composer is on screen.
        private struct ReviewInputTraits: UIViewRepresentable {
            func makeUIView(context _: Context) -> Anchor {
                let anchor = Anchor()
                anchor.isUserInteractionEnabled = false
                return anchor
            }

            func updateUIView(_ anchor: Anchor, context _: Context) {
                anchor.configure()
            }

            final class Anchor: UIView {
                override func layoutSubviews() {
                    super.layoutSubviews()
                    configure()
                }

                private weak var editor: UITextView?

                func configure() {
                    guard let window, !bounds.isEmpty else { return }
                    let area = convert(bounds, to: window).insetBy(dx: -1, dy: -1)
                    if let editor, editor.window !== window || !area.contains(editor.convert(editor.bounds, to: window)) {
                        self.editor = nil
                    }
                    if editor == nil {
                        var parent = superview
                        while let view = parent, editor == nil {
                            editor = textView(in: view, inside: area)
                            parent = view.superview
                        }
                    }
                    guard let editor,
                          editor.smartQuotesType != .no || editor.smartDashesType != .no ||
                          editor.smartInsertDeleteType != .no || editor.spellCheckingType != .yes
                    else {
                        return
                    }
                    editor.smartQuotesType = .no
                    editor.smartDashesType = .no
                    editor.smartInsertDeleteType = .no
                    editor.spellCheckingType = .yes
                    if editor.isFirstResponder {
                        editor.reloadInputViews()
                    }
                }

                private func textView(in view: UIView, inside area: CGRect) -> UITextView? {
                    for child in view.subviews.reversed() where !child.isHidden {
                        let frame = child.convert(child.bounds, to: window)
                        guard frame.intersects(area) else { continue }
                        if let editor = child as? UITextView, area.contains(frame) {
                            return editor
                        }
                        if let editor = textView(in: child, inside: area) {
                            return editor
                        }
                    }
                    return nil
                }
            }
        }

        /// Only the line limit depends on the available space. The vertical field handles wrapping,
        /// scroll position and insertion point visibility together.
        private func reviewLines(fitting height: CGFloat) -> ClosedRange<Int> {
            let maximum = UIDevice.current.userInterfaceIdiom == .phone ? 8 : lines.upperBound
            guard reviewLineHeight > 0 else { return 1 ... maximum }
            let step = reviewLineHeight + PRStyle.bodyLineSpacing
            let count = Int(min(CGFloat(maximum), (height + PRStyle.bodyLineSpacing) / step))
            return 1 ... max(1, count)
        }
    #endif

    private var leadingButtons: some View {
        HStack(spacing: 0) {
            if sendAtLeading {
                sendButton
            }
            if let ask {
                if sendAtLeading {
                    PRControlGap()
                }
                Button("Ask AI", systemImage: AppIcon.askAI.symbol) { ask(trimmed) }
                    .buttonStyle(PRButtonStyle(.secondary, iconOnly: true, horizontalHitOutset: 0))
                    .accessibilityLabel("Ask AI")
                    .accessibilityIdentifier("inline-composer-ask")
            }
        }
        // As tall as its tallest button, so each gap fills the row.
        .fixedSize(horizontal: false, vertical: true)
    }

    private var trailingButtons: some View {
        HStack(spacing: 0) {
            Button("Cancel", action: cancel)
                .buttonStyle(PRButtonStyle(.plain, horizontalHitOutset: 0))
            if let alternate {
                PRControlGap()
                Button(alternate.title) { Task { await submit(through: alternate.send) } }
                    .buttonStyle(PRButtonStyle(.secondary, horizontalHitOutset: 0))
                    .disabled(isSending || trimmed.isEmpty)
                    .accessibilityIdentifier("inline-composer-alternate")
            }
            if !sendAtLeading {
                PRControlGap()
                sendButton
            }
        }
        // As tall as its tallest button, so each gap fills the row.
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var sendButton: some View {
        #if os(macOS)
            if reviewHeight != nil {
                submitButton
                    .help("\(buttonTitle) (⌘↩)")
                    .keyboardShortcut(.return, modifiers: .command)
            } else {
                submitButton
            }
        #else
            submitButton
        #endif
    }

    private var submitButton: some View {
        Button {
            Task { await submit(through: send) }
        } label: {
            if isSending {
                ProgressView()
                    .controlSize(.small)
                    .tint(Color.onAccent)
            } else {
                Text(buttonTitle)
            }
        }
        .buttonStyle(PRButtonStyle(.primary, horizontalHitOutset: 0))
        .disabled(isSending || (needsText && trimmed.isEmpty))
        .accessibilityIdentifier("inline-composer-send")
    }

    private var trimmed: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func submit(through send: (String) async throws -> Void) async {
        guard !isSending else { return }
        isSending = true
        defer { isSending = false }
        do {
            try await send(text.asPosted)
            posted += 1
        } catch {
            withAnimation(AppMotion.fold) { failure = error.localizedDescription }
        }
    }
}

extension String {
    /// The words as they are posted: without the empty lines before and after them, or the space at their end. The
    /// first line keeps its indent, which is Markdown's: four spaces start a code block, as on GitHub.
    var asPosted: String {
        var lines = split(separator: "\n", omittingEmptySubsequences: false)[...]
        while let first = lines.first, first.allSatisfy(\.isWhitespace) {
            lines.removeFirst()
        }
        var words = lines.joined(separator: "\n")
        while words.last?.isWhitespace == true {
            words.removeLast()
        }
        return words
    }
}

extension View {
    /// A row whose newest files would not download, with a line under it saying so.
    func notUpdated(_ isNotUpdated: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            self
            if isNotUpdated {
                PRNotUpdatedNote()
                    .transition(.fold)
            }
        }
        .animation(AppMotion.fold, value: isNotUpdated)
    }

    /// The row whose PR (or chat) is open beside the list, on a wide screen.
    public func selected(_ isSelected: Bool) -> some View {
        overlay {
            if isSelected {
                Color.groundFill
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .animation(AppMotion.swap, value: isSelected)
    }
}

/// Under a row whose newest files would not download: it shows the last good revision until a pull tries again.
struct PRNotUpdatedNote: View {
    #if os(macOS)
        private var avatarWidth: CGFloat {
            PrListGrid.avatar * MacTextSize.layoutScale
        }
    #else
        @ScaledMetric(relativeTo: .subheadline) private var avatarWidth = PrListGrid.avatar
    #endif

    var body: some View {
        Text("Couldn't update · Pull to try again")
            .font(.appCaption)
            .foregroundStyle(Color.toneWaiting)
            .padding(.leading, Space.lg + avatarWidth + PrListGrid.gutter)
            .padding(.bottom, Space.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .blockGround()
            .accessibilityIdentifier("pr-not-updated")
    }
}
