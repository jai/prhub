import PRKitCore
import PRKitDesign
import SwiftUI

extension PRPendingComment {
    /// Returns pending comments ordered deterministically top-to-bottom to match the diff's file order (`files` index)
    /// and ascending line numbers within each file. File-level comments (`line == nil`) appear at the top of their
    /// file; comments whose path is not in `files` follow at the end, grouped deterministically by path and line.
    static func ordered(_ comments: [PRPendingComment], files: [String]) -> [PRPendingComment] {
        guard comments.count > 1 else {
            return comments
        }
        let fileOrder = Dictionary(files.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        return comments.enumerated().sorted { lhs, rhs in
            let lhsRank = fileOrder[lhs.element.path]
            let rhsRank = fileOrder[rhs.element.path]
            switch (lhsRank, rhsRank) {
            case let (left?, right?) where left != right:
                return left < right
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            case (.none, .none) where lhs.element.path != rhs.element.path:
                return lhs.element.path < rhs.element.path
            default:
                break
            }
            let lhsLine = lhs.element.line ?? 0
            let rhsLine = rhs.element.line ?? 0
            if lhsLine != rhsLine {
                return lhsLine < rhsLine
            }
            let lhsSide = lhs.element.side == .left ? 0 : 1
            let rhsSide = rhs.element.side == .left ? 0 : 1
            if lhsSide != rhsSide {
                return lhsSide < rhsSide
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }
}

/// Lists every pending comment on the PR's unsubmitted review (GitHub's pending review and local drafts): each row
/// shows its file/line location and body preview, jumps straight to that location in the diff on tap, and supports
/// inline editing, deletion, and retrying refused comments.
struct PRPendingCommentsSheet: View {
    let session: PRSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.pullRequestOpener) private var opener

    private var comments: [PRPendingComment] {
        session.orderedPending
    }

    var body: some View {
        #if os(macOS)
            VStack(spacing: 0) {
                macHeader
                Divider()
                content
            }
            .prKitMacTextScaled()
            .frame(minWidth: 460, idealWidth: 520, minHeight: 300, idealHeight: 440)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("pr-pending-sheet")
            .onExitCommand { dismiss() }
            .macDismissOnOutsideClick { dismiss() }
            .onChange(of: session.pending.isEmpty) { _, isEmpty in
                if isEmpty {
                    dismiss()
                }
            }
        #else
            NavigationStack {
                content
                    .navigationTitle("Pending comments")
                    .inlineNavigationTitle()
                    .toolbar {
                        ToolbarItem(placement: .barTrailing) {
                            Button("Done") { dismiss() }
                                .accessibilityIdentifier("pr-pending-sheet-close")
                        }
                    }
            }
            .presentationDetents([.medium, .large])
            .presentedScrollMargins()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("pr-pending-sheet")
            .onChange(of: session.pending.isEmpty) { _, isEmpty in
                if isEmpty {
                    dismiss()
                }
            }
        #endif
    }

    #if os(macOS)
        private var macHeader: some View {
            HStack(spacing: Space.sm) {
                Text("Pending comments · \(comments.count)")
                    .font(.appSubheadline.weight(.semibold))
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button { dismiss() } label: {
                    Label("Close", systemImage: AppIcon.close.symbol)
                        .labelStyle(.iconOnly)
                        .font(.appFootnote)
                        .foregroundStyle(Color.inkQuiet)
                        .frame(width: PRStyle.controlHeight, height: PRStyle.controlHeight)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .help("Close (Esc)")
                .accessibilityLabel("Close")
                .accessibilityIdentifier("pr-pending-sheet-close")
            }
            .padding(.horizontal, PRStyle.inset)
            .padding(.vertical, Space.sm)
            .background(Color.groundCard)
        }
    #endif

    private var content: some View {
        Group {
            if comments.isEmpty {
                Text("No pending comments.")
                    .font(.appFootnote)
                    .foregroundStyle(Color.inkQuiet)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(Space.lg)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.sm) {
                        ForEach(comments) { comment in
                            PRPendingSheetRow(
                                comment: comment,
                                canJump: session.canJumpToDiff(for: comment),
                                actions: PRPendingActions(session),
                                jump: { jump(to: comment) }
                            )
                        }
                    }
                    .padding(PRStyle.inset)
                }
                .presentedScrollMargins()
            }
        }
        .background(Color.groundPage)
    }

    private func jump(to comment: PRPendingComment) {
        let jumped = session.show(pending: comment)
        dismiss()
        if jumped, !session.isDiffOnScreen {
            opener?.showDiff(of: session)
        }
    }
}

/// One pending comment inside `PRPendingCommentsSheet`: status chips, Edit/Delete actions, a tappable location and body
/// preview that jumps straight to the diff, and any refusal details with recovery buttons.
private struct PRPendingSheetRow: View {
    let comment: PRPendingComment
    let canJump: Bool
    let actions: PRPendingActions
    let jump: () -> Void

    var body: some View {
        let text = actions.editText(comment)
        VStack(alignment: .leading, spacing: Space.sm) {
            HStack(spacing: Space.xs) {
                StatusChip(text: "Pending", tint: Color.toneWaiting)
                if comment.isOutdated {
                    StatusChip(text: "Outdated", tint: Color.toneWaiting)
                }
                if comment.isFile {
                    StatusChip(text: "File", tint: Color.inkQuiet)
                }
                if comment.thread != nil {
                    StatusChip(text: "Reply", tint: Color.inkQuiet)
                }
                Spacer(minLength: Space.xs)
                if text.wrappedValue == nil {
                    Button("Edit") {
                        withAnimation(AppMotion.fold) { text.wrappedValue = comment.body }
                    }
                    .accessibilityIdentifier("pr-pending-sheet-edit-\(comment.id)")
                    Button("Delete", role: .destructive) { actions.remove(comment) }
                        .accessibilityIdentifier("pr-pending-sheet-delete-\(comment.id)")
                }
            }
            .buttonStyle(PRButtonStyle(.plain))

            if text.wrappedValue != nil {
                InlineComposer(text: text.whileOpen, placeholder: "Comment", buttonTitle: "Save", lines: 1 ... 6) { words in
                    actions.edit(comment, words)
                } cancel: {
                    withAnimation(AppMotion.fold) { text.wrappedValue = nil }
                }
                .transition(.cardFold)
            } else {
                Button(action: jump) {
                    HStack(alignment: .center, spacing: Space.sm) {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text(verbatim: comment.location)
                                .font(.appCaption.monospaced())
                                .foregroundStyle(Color.inkQuiet)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(comment.body)
                                .font(.appFootnote)
                                .foregroundStyle(Color.ink)
                                .lineLimit(4)
                                .multilineTextAlignment(.leading)
                        }
                        Spacer(minLength: Space.xs)
                        if canJump {
                            Image(AppIcon.drillIn)
                                .font(.appCaption2.weight(.semibold))
                                .foregroundStyle(Color.inkQuiet)
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, Space.xs)
                    .padding(.horizontal, Space.xs)
                    .contentShape(.rect)
                }
                .buttonStyle(PRPendingJumpRowStyle())
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(comment.location), \(comment.body)")
                .accessibilityHint(canJump ? "Jump to comment in diff" : "Show pending comment")
                .accessibilityIdentifier("pr-pending-row-\(comment.id)")

                if let failure = comment.failure {
                    refusal(failure)
                }
            }
        }
        .padding(PRStyle.inset)
        .prCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pr-pending-sheet-card-\(comment.id)")
    }

    @ViewBuilder
    private func refusal(_ reason: String) -> some View {
        Text(reason)
            .font(.appFootnote)
            .foregroundStyle(Color.toneBad)
        HStack(spacing: Space.sm) {
            Button("Try again") { actions.retry(comment) }
            if canGoOnFile {
                Button("Add to the file instead") { actions.addToFile(comment) }
            }
        }
        .buttonStyle(PRButtonStyle(.secondary))
    }

    private var canGoOnFile: Bool {
        guard case let .device(draft) = comment.origin else {
            return false
        }
        return draft.isFile != true
    }
}

/// Tappable jump row inside `PRPendingCommentsSheet` with hover and press feedback.
private struct PRPendingJumpRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PRPendingJumpRowBody(configuration: configuration)
    }
}

private struct PRPendingJumpRowBody: View {
    let configuration: ButtonStyle.Configuration
    @State private var isHovered = false

    private var fill: Color {
        if configuration.isPressed {
            return .groundFill
        }
        return isHovered ? .groundHover : .clear
    }

    var body: some View {
        let styled = configuration.label
            .opacity(configuration.isPressed ? PRStyle.pressedOpacity : 1)
            .background(fill, in: RoundedRectangle(cornerRadius: PRStyle.controlRadius, style: .continuous))
            .onHover { isHovered = $0 }
            .animation(AppMotion.press, value: configuration.isPressed)
            .animation(AppMotion.press, value: isHovered)
        #if os(macOS)
            styled.pointerStyle(.link)
        #else
            styled
        #endif
    }
}
