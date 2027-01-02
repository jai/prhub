import PRKitCore
import PRKitDesign
import SwiftUI

/// What a review button opens in the bottom bar: Approve, Request changes or Comment. The PR's page and its diff send a
/// review through these, the one way.
enum PRReviewAction {
    case approve, requestChanges, comment

    init(_ event: PRReviewEvent) {
        switch event {
        case .approve: self = .approve
        case .requestChanges: self = .requestChanges
        case .comment: self = .comment
        }
    }

    var title: String {
        switch self {
        case .approve: "Approve"
        case .requestChanges: "Request changes"
        case .comment: "Comment"
        }
    }

    var icon: AppIcon {
        switch self {
        case .approve: .reviewApproved
        case .requestChanges: .reviewChangesRequested
        case .comment: .reviewCommented
        }
    }

    /// Approve is the good tone and Request changes the bad one; Comment keeps the accent.
    var tone: Color? {
        switch self {
        case .approve: Color.toneGood
        case .requestChanges: Color.toneBad
        case .comment: nil
        }
    }

    /// The words once it is your standing review. Comment never stands: it is not a verdict.
    var doneTitle: String? {
        switch self {
        case .approve: "Approved"
        case .requestChanges: "Changes requested"
        case .comment: nil
        }
    }

    /// What VoiceOver says for its button, whether the bar shows words or icons: what you did once it is your standing
    /// review, else what it does.
    func spokenTitle(yourReview: PRJaiReview?) -> String {
        isYours(yourReview) ? doneTitle ?? title : title
    }

    func isYours(_ review: PRJaiReview?) -> Bool {
        switch (self, review) {
        case (.approve, .approved), (.requestChanges, .changesRequested): true
        default: false
        }
    }

    var identifier: String {
        switch self {
        case .approve: "pr-review-approve"
        case .requestChanges: "pr-review-request-changes"
        case .comment: "pr-review-comment"
        }
    }

    var target: PRComposerTarget {
        switch self {
        case .approve: .review(.approve)
        case .requestChanges: .review(.requestChanges)
        case .comment: .comment
        }
    }

    /// Submitting pending line comments finishes the review request. A conversation comment leaves it open.
    func target(hasDrafts: Bool) -> PRComposerTarget {
        self == .comment && hasDrafts ? .review(.comment) : target
    }

    func submitTitle(hasDrafts: Bool) -> String {
        self == .comment && hasDrafts ? "Submit review" : title
    }
}

/// The review buttons as one bar across the width they are given, each the same width. When one's words don't fit,
/// all of them show their icons instead, together; each keeps its words as its accessibility label. The author can only
/// comment on their own PR. Your standing review is chosen: its tone's ground, its icon and what you did. Another tap
/// still opens its box, to send it again or change it.
struct PRReviewBar: View {
    let isAuthor: Bool
    var yourReview: PRJaiReview?
    let open: (PRReviewAction) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            bar(showsWords: true)
            bar(showsWords: false)
        }
    }

    /// No `ForEach`: `ViewThatFits` makes a `ForEach`'s views while it lays out, which iOS can do on SwiftUI's render
    /// thread, and the main-actor closure traps there.
    private func bar(showsWords: Bool) -> some View {
        EqualWidths(spacing: Space.sm) {
            if !isAuthor {
                button(.approve, showsWords: showsWords)
                button(.requestChanges, showsWords: showsWords)
            }
            button(.comment, showsWords: showsWords)
        }
        .overlay {
            if !isAuthor {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    PRControlGap()
                    Spacer(minLength: 0)
                    PRControlGap()
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func button(_ action: PRReviewAction, showsWords: Bool) -> some View {
        let isYours = action.isYours(yourReview)
        let styleKind: PRButtonStyle.Kind = if isYours {
            .chosen
        } else if action.tone != nil {
            .tinted
        } else {
            .neutral
        }
        return Button { open(action) } label: {
            Group {
                if showsWords, isYours, let done = action.doneTitle {
                    Label(done, systemImage: action.icon.symbol)
                        .lineLimit(1)
                } else if showsWords {
                    Text(action.title)
                        .lineLimit(1)
                } else {
                    Image(action.icon)
                }
            }
            .frame(maxWidth: .infinity)
        }
        // The gap belongs to neither adjacent action. Keep the extra vertical touch area.
        .buttonStyle(PRButtonStyle(styleKind, inset: PRStyle.barButtonInset, horizontalHitOutset: 0))
        .tint(action.tone)
        .accessibilityLabel(action.spokenTitle(yourReview: yourReview))
        .accessibilityAddTraits(isYours ? .isSelected : [])
        .accessibilityIdentifier(action.identifier)
        .animation(AppMotion.swap, value: isYours)
    }
}

/// The review's place on a PR's page and on its diff: what goes with it, the bar, and what GitHub said. A button opens
/// its box, or switches the open box to it; it never closes it, as a second tap on Approve did just above the box's own
/// Approve (jai/prhub#230). Cancel and Send close it.
struct PRReviewActions: View {
    let session: PRSession
    let isAuthor: Bool
    /// The page says it under its status instead, by Merge.
    var showsNotice = true
    @Binding var action: PRReviewAction?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            PRPendingComments(session: session)
            PRReviewBar(isAuthor: isAuthor, yourReview: session.yourReview) { next in
                withAnimation(AppMotion.fold) { action = next }
            }
            if showsNotice, let notice = session.notice {
                PRNoticeText(notice: notice)
            }
        }
    }
}

/// A composer can switch actions in place. Closing after Submit is part of the send, not a dismissal.
struct PRApprovalComposer {
    private var isOpen = false

    mutating func show(_ approval: Bool) -> PRApprovalStep? {
        guard isOpen != approval else { return nil }
        isOpen = approval
        return approval ? .open : .dismiss
    }

    mutating func submit() -> PRApprovalStep {
        isOpen = false
        return .submit
    }
}

/// The words for the review the bar opened, in the bottom bar. Cancel closes it; sending it locks the words and closes
/// it at once, and the review goes on in the background with its toast (`PRReviewToast`). Either way the keyboard goes
/// first, with the close: left to the box's removal, it stayed up over the page for half a second after the box had
/// gone, and after Send it came back up (jai/prhub#230).
struct PRReviewComposer: View {
    let session: PRSession
    let action: PRReviewAction
    /// Under the diff the box takes the bar's place, so it says what goes with the review; on the page the bar above
    /// it already does.
    var showsPending = true
    var heightLimit: CGFloat
    /// The host's focus for the words, when it puts the keyboard away itself (the PR page).
    var focus: FocusState<Bool>.Binding?
    /// After the review has gone to the toast, once the box has closed.
    var sent: () -> Void = {}
    let close: () -> Void
    /// Sent: the box is read-only while it closes.
    @State private var isSent = false
    @State private var approval = PRApprovalComposer()
    @State private var headingHeight: CGFloat = 0
    @Environment(\.handedness) private var handedness

    var body: some View {
        // Under the diff the bar offers the box all the height above the keyboard: `.frame(maxHeight:)` took all of it,
        // the words in its middle and the diff gone behind it (jai/prhub#220). The cap only ever makes the box shorter.
        PRHeightCap(limit: max(0, heightLimit)) {
            box
        }
        .tint(action == .requestChanges ? action.tone : nil)
        .onAppear { trackApproval(action == .approve) }
        .onChange(of: action) { _, next in trackApproval(next == .approve) }
        .onDisappear { trackApproval(false) }
    }

    private var box: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            if showsPending || action == .requestChanges {
                VStack(alignment: .leading, spacing: Space.sm) {
                    if action == .requestChanges {
                        Text(action.title)
                            .font(.appFootnote.weight(.semibold))
                            .foregroundStyle(Color.toneBad)
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("pr-request-changes-heading")
                    }
                    if showsPending {
                        PRPendingComments(session: session)
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headingHeight = $0 }
            }
            composer
        }
    }

    private func trackApproval(_ open: Bool) {
        if let step = approval.show(open) {
            session.model.recordApproval(step, session.ref)
        }
    }

    private var editorAndControlsHeight: CGFloat {
        let heading = showsPending || action == .requestChanges ? headingHeight + Space.sm : 0
        return max(0, heightLimit - heading)
    }

    private var composer: some View {
        let hasDrafts = session.pendingGoing > 0
        let target = action.target(hasDrafts: hasDrafts)
        return InlineComposer(
            text: session.text(for: target),
            placeholder: action == .approve ? "Add a note, or just approve" : "Say something",
            buttonTitle: action.submitTitle(hasDrafts: hasDrafts),
            needsText: action != .approve && !hasDrafts,
            sendAtLeading: HandednessPolicy.sendButtonAtLeading(
                for: handedness,
                isApproveAction: action == .approve
            ),
            reviewHeight: editorAndControlsHeight,
            focus: focus
        ) { text in
            guard !isSent else { return }
            if action == .approve {
                session.model.recordApproval(approval.submit(), session.ref)
            }
            do {
                try session.submitReview(text, to: target)
            } catch {
                if action == .approve {
                    session.model.recordApproval(.failure, session.ref)
                }
                throw error
            }
            isSent = true
            session.discardText(for: target)
            PRPlatform.endEditing()
            close()
            sent()
        } cancel: {
            session.discardText(for: target)
            PRPlatform.endEditing()
            close()
        }
        .disabled(isSent)
    }
}

/// At most `limit` tall, and never taller than the view itself: it is offered the smaller of the two and takes what it
/// needs of that. `.frame(maxHeight:)` would also stretch the view to whatever height is offered, up to the limit, and
/// centre it there. A view still taller than the limit (a restored long draft before its lines are measured, the
/// largest text in landscape) keeps its bottom, Send and Cancel, on the keyboard and runs over at the top.
struct PRHeightCap: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let size = view.sizeThatFits(capped(proposal))
        guard size.height > limit else { return size }
        // Taller than the limit: it reports the limit. Offered no height (the page's scroll view), it is measured again at
        // the limit.
        let atLimit = view.sizeThatFits(ProposedViewSize(width: proposal.width, height: limit))
        return CGSize(width: atLimit.width, height: limit)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        subviews.first?.place(
            at: CGPoint(x: bounds.minX, y: bounds.maxY), anchor: .bottomLeading,
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height)
        )
    }

    private func capped(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: proposal.width, height: proposal.height.map { min($0, limit) })
    }
}

/// What goes with the review, over its buttons and its box: how many pending comments, GitHub's and this device's, and
/// in plain words what will not go because GitHub refused it. Tapping opens the Pending Comments sheet.
private struct PRPendingComments: View {
    let session: PRSession
    @State private var isShowingPending = false

    var body: some View {
        let going = session.pendingGoing
        let refused = PRPendingWords.refused(comments: session.pendingNotGoing, changes: session.pendingChangesRefused)
        Group {
            if going > 0 {
                bannerButton(
                    text: PRPendingWords.going(going),
                    tone: Color.toneWaiting,
                    identifier: "pr-pending-comments"
                )
            }
            if let refused {
                if going > 0 {
                    Text(refused)
                        .font(.appFootnote)
                        .foregroundStyle(Color.toneBad)
                        .accessibilityIdentifier("pr-pending-refused")
                } else {
                    bannerButton(
                        text: refused,
                        tone: Color.toneBad,
                        identifier: "pr-pending-refused"
                    )
                }
            }
        }
        .sheet(isPresented: $isShowingPending) {
            PRPendingCommentsSheet(session: session)
        }
    }

    private func bannerButton(text: String, tone: Color, identifier: String) -> some View {
        Button {
            isShowingPending = true
        } label: {
            HStack(spacing: Space.sm) {
                Text(text)
                    .font(.appFootnote.weight(.semibold))
                    .foregroundStyle(tone)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: Space.sm)
                Image(AppIcon.drillIn)
                    .font(.appCaption2.weight(.semibold))
                    .foregroundStyle(tone)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: PRStyle.controlHeight, alignment: .leading)
            .padding(.horizontal, Space.sm)
            .padding(.vertical, Space.xs)
            .contentShape(.rect)
        }
        .buttonStyle(PRPendingBannerButtonStyle())
        .accessibilityLabel(text)
        .accessibilityHint("View pending comments")
        .accessibilityIdentifier(identifier)
    }
}

/// Tappable object button style for the pending-comments review banner (DESIGN.md, Tappable objects).
private struct PRPendingBannerButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PRPendingBannerBody(configuration: configuration)
    }
}

private struct PRPendingBannerBody: View {
    let configuration: ButtonStyle.Configuration
    @State private var isHovered = false

    private var fill: Color {
        if configuration.isPressed {
            return .groundFill
        }
        return isHovered ? .groundHover : .groundCard
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PRStyle.controlRadius, style: .continuous)
        let styled = configuration.label
            .opacity(configuration.isPressed ? PRStyle.pressedOpacity : 1)
            .background(fill, in: shape)
            .overlay(shape.strokeBorder(Color.line, lineWidth: PRStyle.hairline))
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

extension View {
    /// A scroll container reports its usable height after the system accounts for the bars and keyboard.
    /// Its visible rectangle also includes the content insets, which may exceed the container itself.
    func onReviewViewportChange(_ update: @escaping (CGFloat) -> Void) -> some View {
        onScrollGeometryChange(for: CGFloat.self) { @Sendable geometry in
            geometry.containerSize.height
        } action: { _, height in
            update(height)
        }
    }
}
