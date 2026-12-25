import AgentChatKit
import PRKitDesign
import SwiftUI

/// Full-width Ask AI conversation built directly on `AgentChatKit`'s public scroll, markdown, delivery-tick, and
/// composer primitives. Assistant messages expand to fill the full readable width of the sheet or standalone macOS
/// window (avoiding `SessionBubble`'s fixed 75% `BubbleColumnLayout` cap in AgentChatKit v0.13.1), and every message
/// renders in PRHub's unified `.appFootnote` typography so Ask chat scales in lockstep with the PR description.
struct PRAskConversation<Extras: View, Footer: View, Composer: View>: View {
    struct Configuration {
        let messages: [ChatMessage]
        let emptyText: String?
        let sent: Int
        let readsEnd: Binding<Bool>
        let focus: FocusState<Bool>.Binding
    }

    let config: Configuration
    @ViewBuilder let extras: (ChatMessage) -> Extras
    @ViewBuilder let footer: () -> Footer
    @ViewBuilder let composer: () -> Composer
    @Environment(\.chatTheme) private var theme
    #if os(macOS)
        @AppStorage(MacTextSize.key) private var macTextScale = MacTextSize.standard
    #else
        private let macTextScale = 1.0
    #endif

    private static var endID: String {
        "chatEnd"
    }

    var body: some View {
        ScrollViewReader { proxy in
            ChatScroll {
                VStack(alignment: .leading, spacing: Space.sm) {
                    if config.messages.isEmpty, let emptyText = config.emptyText {
                        Text(emptyText)
                            .font(theme.typography.body?.font ?? .appFootnote)
                            .foregroundStyle(Color.inkQuiet)
                            .padding(Space.md)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(config.messages) { message in
                        PRAskMessageRow(
                            message: message,
                            macTextScale: macTextScale,
                            extras: { extras(message) }
                        )
                        .equatable()
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier(message.accessibilityIdentifier)
                        .transition(.opacity.animation(AppMotion.fold))
                    }
                    footer()
                    Color.clear
                        .frame(height: Space.md)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, Space.lg)
                .padding(.top, Space.md)
                .id(Self.endID)
                .transaction(value: config.messages) { @Sendable transaction in transaction.animation = nil }
            }
            .followsChatEnd(
                proxy, endID: Self.endID, readsEnd: config.readsEnd, isLoadingEarlier: false, sent: config.sent
            )
            .dismissesKeyboard(config.focus)
            .overlay(alignment: .bottomTrailing) {
                if !config.readsEnd.wrappedValue {
                    scrollToEndButton {
                        config.readsEnd.wrappedValue = true
                        withAnimation(AppMotion.fold) { proxy.scrollTo(Self.endID, anchor: .bottom) }
                    }
                    .padding(Space.lg)
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .animation(AppMotion.fold, value: config.readsEnd.wrappedValue)
            .onAppear { proxy.scrollTo(Self.endID, anchor: .bottom) }
        }
        .safeAreaBar(edge: .bottom) { composer() }
    }

    private func scrollToEndButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(AppIcon.scrollToEnd)
                .font(theme.typography.control?.font ?? .appFootnote.weight(.semibold))
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(theme.controlSize)
        .accessibilityLabel("Scroll to the newest")
        .accessibilityIdentifier("chat-scroll-to-end")
    }
}

/// One Ask message row: assistant answers fill the full conversation width; the user's own questions sit right-aligned
/// in an accent bubble. Conforms to `Equatable` (including `macTextScale`) so unchanged messages skip redundant
/// Markdown re-parsing while still redrawing immediately on View → Make Text Bigger / Smaller.
private struct PRAskMessageRow<Extras: View>: View, Equatable {
    let message: ChatMessage
    let macTextScale: Double
    @ViewBuilder let extras: () -> Extras
    @Environment(\.chatTheme) private var theme
    #if os(macOS)
        @State private var isSelectingWords = true
    #else
        private let isSelectingWords = false
    #endif

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        !lhs.message.hasExtras && !rhs.message.hasExtras
            && lhs.message == rhs.message
            && lhs.macTextScale == rhs.macTextScale
    }

    private var isMine: Bool {
        message.role == .mine
    }

    private var bodyFont: Font {
        theme.typography.body?.font ?? .appFootnote
    }

    private var bodyLineSpacing: CGFloat {
        theme.typography.body?.lineSpacing ?? PRStyle.bodyLineSpacing
    }

    private var headingFont: Font {
        theme.typography.objectTitle?.font ?? .appSubheadline.weight(.semibold)
    }

    private var metaFont: Font {
        theme.typography.meta?.font ?? .appCaption
    }

    var body: some View {
        if isMine {
            PRAskUserColumnLayout {
                userMessage
            }
        } else {
            assistantMessage
        }
    }

    private var assistantMessage: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            MarkdownText(
                message.text,
                headingFont: headingFont,
                isSelectable: isSelectingWords
            )
            .font(bodyFont)
            .lineSpacing(bodyLineSpacing)
            .padding(ChatStyle.bubbleInsets)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(Color.ink)
            .background(
                AnyShapeStyle(.fill.secondary),
                in: .rect(cornerRadius: ChatStyle.radius, style: .continuous)
            )
            .contentShape(.rect(cornerRadius: ChatStyle.radius, style: .continuous))
            .contextMenu { messageMenu }
            #if os(macOS)
                .overlay {
                    if isSelectingWords {
                        PRAskMessageMenu(copy: copyMessage, stop: toggleSelection)
                            .accessibilityHidden(true)
                    }
                }
            #endif
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("pr-ask-assistant-bubble")
            captionLine
            if message.hasExtras {
                extras()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var userMessage: some View {
        VStack(alignment: .trailing, spacing: Space.xs) {
            Text(message.text)
                .askSelectable(isSelectingWords)
                .font(bodyFont)
                .lineSpacing(bodyLineSpacing)
                .padding(ChatStyle.bubbleInsets)
                .foregroundStyle(Color.onBubble)
                .background(
                    AnyShapeStyle(.tint),
                    in: .rect(cornerRadius: ChatStyle.radius, style: .continuous)
                )
                .contentShape(.rect(cornerRadius: ChatStyle.radius, style: .continuous))
                .contextMenu { messageMenu }
            if let ticks = message.ticks {
                DeliveryTicksLine(ticks: ticks, date: message.date, about: message.text)
            } else {
                captionLine
            }
            if message.hasExtras {
                extras()
            }
        }
    }

    @ViewBuilder private var captionLine: some View {
        let words = [
            message.date?.formatted(date: .omitted, time: .shortened),
            message.footnote,
        ].compactMap(\.self).joined(separator: " · ")
        if !words.isEmpty {
            Text(words)
                .font(metaFont)
                .foregroundStyle(Color.inkQuiet)
        }
    }

    @ViewBuilder private var messageMenu: some View {
        Button("Copy", systemImage: AppIcon.copy.symbol, action: copyMessage)
            .accessibilityIdentifier("bubble-copy")
        #if os(macOS)
            Button(
                isSelectingWords ? "Stop Selecting" : "Select Text", systemImage: AppIcon.selectText.symbol, action: toggleSelection
            )
            .accessibilityIdentifier("bubble-select")
        #endif
    }

    private func copyMessage() {
        Pasteboard.copy(message.text)
    }

    #if os(macOS)
        private func toggleSelection() {
            isSelectingWords.toggle()
        }
    #endif
}

/// Right-aligned layout for user questions: leaves a clean leading inset so user prompts read at a glance while
/// assistant messages fill the full width.
struct PRAskUserColumnLayout: Layout {
    static let maxShare: CGFloat = 0.82

    static func widest(in width: CGFloat) -> CGFloat {
        let roomy = width - ChatStyle.otherSide
        return max(0, width < ChatStyle.shareFrom ? roomy : min(roomy, width * maxShare))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        guard let bubble = subviews.first else {
            return .zero
        }
        guard let width = proposal.width, width.isFinite else {
            return bubble.sizeThatFits(proposal)
        }
        let size = bubble.sizeThatFits(ProposedViewSize(width: Self.widest(in: width), height: proposal.height))
        return CGSize(width: width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        guard let bubble = subviews.first else {
            return
        }
        let offered = ProposedViewSize(width: Self.widest(in: bounds.width), height: proposal.height)
        let size = bubble.sizeThatFits(offered)
        let originX = bounds.maxX - size.width
        bubble.place(at: CGPoint(x: originX, y: bounds.minY), anchor: .topLeading, proposal: offered)
    }
}

private extension View {
    @ViewBuilder func askSelectable(_ isOn: Bool) -> some View {
        if isOn {
            textSelection(.enabled)
        } else {
            textSelection(.disabled)
        }
    }
}
