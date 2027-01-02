import AgentChatKit
import PRKitCore
import PRKitDesign
import SwiftUI

/// Title and labels at the top, then the way into the diff and the review buttons, above the fold on a phone; under them
/// the PR at a glance, its status, the description and every comment, newest first unless the conversation's toggle says
/// oldest.
struct PRDescriptionView: View {
    let session: PRSession
    let detail: PullRequestDetail
    /// Pushes the diff over this PR; Review changes opens its panel on the key lines too.
    let showDiff: () -> Void
    let reviewChanges: () -> Void
    /// The description editor's height, as last laid out: a change of it is the editor growing as its words do.
    @State private var boxHeight: CGFloat = 0
    @State private var reviewViewport: CGFloat = .greatestFiniteMagnitude
    /// The review box's words have the keyboard: the page's, so a drag or a tap on the page puts it away.
    @FocusState private var isWritingReview: Bool
    /// Edit and Rewrite each ask first: a stray tap on either replaced the page with a box (Jai's feedback, build 300).
    @State private var isConfirmingEdit = false
    @State private var isConfirmingRewrite = false
    #if os(iOS)
        @State private var scrollPosition = ScrollPosition()
        @State private var hasRestoredScroll = false
    #endif
    @State private var viewportSize: CGSize = .zero
    @Environment(\.pullRequestOpener) private var opener
    @Environment(\.handedness) private var handedness
    @Environment(\.duoVerticalToolbarEdge) private var verticalToolbarEdge
    @Environment(\.compactViewport) private var inheritedViewport
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone
    @Environment(\.prReferenceDate) private var referenceDate
    @Environment(\.scenePhase) private var scenePhase
    #if os(iOS)
        @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    @AppStorage("prConversationNewestFirst") private var newestFirst = true
    private static let descriptionEditor = "description-editor"
    private static let pendingList = "pending-list"

    private var compactViewport: PRCompactViewport {
        guard viewportSize.width > 0, viewportSize.height > 0 else {
            return inheritedViewport
        }
        return PRCompactViewport.measure(
            width: viewportSize.width,
            height: viewportSize.height,
            verticalToolbarEdge: verticalToolbarEdge
        )
    }

    private var folds: FoldSet {
        session.folds
    }

    var body: some View {
        ScrollViewReader { proxy in
            triageContainer
                // A key line's comment that has no line in the diff is in the page's list: its press comes here.
                .onChange(of: session.pendingListShows) {
                    withAnimation(AppMotion.fold) { proxy.scrollTo(Self.pendingList, anchor: .top) }
                }
            #if os(iOS)
                // The keyboard's arrival is what covers the description editor that has just opened, Save and all.
                // The keyboard has already moved the page, so the rest happens at once: a hardware key on an iPad
                // swaps the keyboard for its bar and back several times a second, and an animated scroll here
                // overlapped the next change. The app then never went idle again (jai/prhub#200). The review box
                // needs none of this: it sits in the bottom bar, on the keyboard (jai/prhub#230).
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                    reveal(in: proxy, animated: false)
                }
            #endif
                // The description editor grows downwards with each line typed, under the keyboard, Save and all (the bug
                // bash's keyboard bug, 2026-11-10; 13 pt under on an iPhone in the test's picture). It is brought back
                // whole.
                .onChange(of: boxHeight) { _, height in
                    guard height > 0 else { return }
                    Task { @MainActor in reveal(in: proxy) }
                }
        }
        .toolbar {
            if showsNextPRToolbarButton, let nextAction = nextPullRequestAction {
                ToolbarItem(placement: .primaryAction) {
                    Button(action: nextAction) {
                        Label("Next PR", systemImage: AppIcon.nextPullRequest.symbol)
                    }
                    #if os(macOS)
                    .help("Next PR (⌘])")
                    #endif
                    .accessibilityLabel("Next PR")
                    .accessibilityIdentifier("pr-next")
                }
            }
        }
        .animation(AppMotion.fold, value: showsTriageBar)
        .environment(\.compactViewport, compactViewport)
        .onViewportSizeChange { viewportSize = $0 }
    }

    /// The review box that is open, from the session.
    private var action: PRReviewAction? {
        get { session.descriptionReviewAction }
        nonmutating set {
            session.descriptionReviewAction = newValue
            PRInputProbe.shared?.box(open: newValue != nil)
        }
    }

    /// The whole of the description editor, Save included, above the keyboard.
    private func reveal(in proxy: ScrollViewProxy, animated: Bool = true) {
        var transaction = Transaction(animation: animated ? AppMotion.fold : nil)
        transaction.disablesAnimations = !animated
        withTransaction(transaction) {
            if session.openText(for: .description).wrappedValue != nil {
                proxy.scrollTo(Self.descriptionEditor, anchor: .bottom)
            }
        }
    }

    private var page: some View {
        let sectionSpacing = compactViewport.isShortVertical ? Space.sm : Space.md
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: sectionSpacing) {
                // Keep the fixed PR sections non-lazy so cards near the fold (like Description) always lay out on the
                // first pass, while long conversation threads below stay lazy.
                VStack(alignment: .leading, spacing: sectionSpacing) {
                    header
                    // Before anything that can be long: the summary and the status pushed them off a phone's first screen
                    // (Jai's feedback, 2026-11-23).
                    PRChangesCard(detail: detail, showDiff: showDiff, reviewChanges: reviewChanges)
                    PRReviewActions(
                        session: session, isAuthor: detail.isAuthor, showsNotice: false,
                        action: Binding(get: { action }, set: { action = $0 })
                    )
                    PRPendingList(session: session)
                        .id(Self.pendingList)
                    if let changeRequest = session.changeRequestInfo {
                        PRChangeRequestCard(
                            info: changeRequest, checkState: session.changeRequestCheck,
                            offersCheck: session.offersChangeRequestCheck
                        ) {
                            Task { await session.loadChangeRequestCheck(retry: true) }
                        }
                    }
                    if let review = session.reviewCardDetails {
                        // A bug's tap is its line in the diff, as in Key lines.
                        PRKeyLinesSummaryCard(
                            summary: session.summary, onPage: true, pageReview: review, showKeyLines: reviewChanges,
                            generate: { Task { await session.generateReviewDetails() } },
                            showBug: { bug in
                                session.show(bug)
                                showDiff()
                            }
                        )
                    }
                    PRStatusCard(session: session, detail: detail, folds: folds)
                    // By Merge and the description, whose writes it answers for: a review's own answer is its toast.
                    if let notice = session.notice {
                        PRNoticeText(notice: notice)
                    }
                    description
                }
                let entries = detail.conversation(newestFirst: newestFirst)
                if !entries.isEmpty {
                    conversationHeading(count: entries.count)
                }
                ForEach(entries) { entry($0) }
            }
            .padding(.horizontal, compactViewport.usesTightHorizontalChrome ? Space.sm : Space.lg)
            .padding(.vertical, compactViewport.isShortVertical ? Space.sm : Space.lg)
        }
        // A drag or a tap on the page puts the keyboard away, as in Ask; an open review box stays in the bottom bar with
        // its words (jai/prhub#230).
        .dismissesKeyboard($isWritingReview)
        #if os(iOS)
            .scrollPosition($scrollPosition)
            .onScrollGeometryChange(for: CGFloat.self) { @Sendable geometry in
                max(0, geometry.contentOffset.y + geometry.contentInsets.top)
            } action: { _, offsetY in
                if hasRestoredScroll {
                    session.descriptionScrollOffsetY = offsetY
                }
            }
            .onAppear {
                guard !hasRestoredScroll else {
                    return
                }
                let saved = session.descriptionScrollOffsetY
                if saved > 1 {
                    scrollPosition.scrollTo(y: saved)
                }
                hasRestoredScroll = true
            }
        #endif
            .background(Color.groundPage)
            .titleClearOfThePage()
            .task(id: session.changeRequestTaskKey) {
                await session.loadChangeRequestCheckIfNeeded()
            }
            .task(id: scenePhase == .active ? session.reviewWatch : nil) {
                if scenePhase == .active, let watch = session.reviewWatch {
                    await session.watchReviewDetails(watch)
                }
            }
    }

    /// "Conversation" and its count, with the order it is in: a tap flips it, and the phone keeps the choice.
    private func conversationHeading(count: Int) -> some View {
        let title = Text("Conversation · \(count)")
            .font(.appSubheadline.weight(.semibold))
        let orderButton = Button {
            withAnimation(AppMotion.fold) { newestFirst.toggle() }
        } label: {
            IconText(newestFirst ? "Newest first" : "Oldest first", icon: .commentOrder)
                .font(.appCaption)
                .foregroundStyle(.secondary)
                .frame(minHeight: PRStyle.rowHeight)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("pr-conversation-order")

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.sm) {
                title
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: Space.sm)
                orderButton
                    .fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: Space.xs) {
                title
                orderButton
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, compactViewport.isShortVertical ? Space.xs : Space.sm)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: compactViewport.isShortVertical ? Space.xs : Space.sm) {
            HStack(alignment: .top, spacing: Space.sm) {
                Text(detail.title(session.title))
                    .macTextSelection()
                    .font(compactViewport.usesTightHorizontalChrome ? .appSubheadline.weight(.semibold) : .appTitle3.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("pr-title")
                PrStateIcon(state: detail.listState)
            }
            reference
            PRByline(detail: detail)
            tickets
            labels
        }
    }

    /// "acme/web#412 · opened 3 days ago": which PR, and when it was opened, in the words a comment's date is in
    /// (Jai's feedback, 2026-11-26: the PR did not say when it was opened). VoiceOver reads the whole date after it.
    private var reference: some View {
        var resolvedCalendar = calendar
        resolvedCalendar.timeZone = timeZone
        let opened = detail.opened(now: referenceDate ?? .now, locale: locale, calendar: resolvedCalendar)
        let full = detail.openedInFull(locale: locale, calendar: resolvedCalendar, timeZone: timeZone)
        return Text(verbatim: opened.map { "\(session.label) · \($0)" } ?? session.label)
            .font(.appCaption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityValue(Text(verbatim: full ?? ""))
            .accessibilityIdentifier("pr-reference")
    }

    /// The tickets the title and branch name, framed in a tappable card surface where each row is a finger high; the
    /// title above leaves their brackets out.
    @ViewBuilder private var tickets: some View {
        if let tickets = detail.tickets, !tickets.isEmpty {
            ObjectReferenceLines(references: tickets.map(ObjectReference.init), awaitsLinear: false, isRowHigh: true)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("pr-tickets")
        }
    }

    /// Regular label chips, the circular ellipsis label picker after them, and Quick Labels checkboxes.
    private var labels: some View {
        PRHeaderLabels(session: session, detail: detail)
    }

    /// The box the review bar opened, in the bottom bar as under the diff: on the keyboard, where the system puts it,
    /// with no scrolling or measuring of the page's own (jai/prhub#230). One box, whichever answer is chosen:
    /// switching keeps its words and the keyboard (jai/prhub#185). The bar above it stays where it is. However long
    /// the words and large the text, a finger-high strip of the page stays above it, where a drag or a tap puts the
    /// keyboard away: a long draft in the largest text filled all of it (iPhone 17, AX XXL).
    private func composer(_ action: PRReviewAction) -> some View {
        PRReviewComposer(
            session: session, action: action, showsPending: false,
            heightLimit: reviewViewport - Space.sm - Space.md - PRStyle.rowHeight, focus: $isWritingReview
        ) {
            withAnimation(AppMotion.fold) { self.action = nil }
        }
        .bottomStrip()
        .transition(.opacity)
    }

    /// The page's usable height without the bottom bar: the box's height limit, measured behind the page so the box's
    /// own height never feeds back into it (as under the diff).
    private var reviewViewportReader: some View {
        ScrollView { Color.clear }
            .onReviewViewportChange { reviewViewport = $0 }
            .scrollDisabled(true)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var description: some View {
        Group {
            let text = session.openText(for: .description)
            if text.wrappedValue != nil {
                InlineComposer(
                    text: text.whileOpen, placeholder: "Describe the change", buttonTitle: "Save", needsText: false,
                    sendAtLeading: HandednessPolicy.sendButtonAtLeading(for: handedness, isApproveAction: false)
                ) { try await session.send($0, to: .description) } cancel: {
                    session.discardText(for: .description)
                }
                #if os(iOS)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { boxHeight = $0 }
                #endif
                .id(Self.descriptionEditor)
                .transition(.cardFold)
            } else {
                let text = detail.body.isEmpty ? "No description." : PRMarkdown.clean(detail.body)
                let opening = PRMarkdown.leadingHeading(text)
                VStack(alignment: .leading, spacing: Space.sm) {
                    descriptionActions(heading: opening?.heading)
                    if opening == nil {
                        Divider()
                    }
                    let body = opening?.rest ?? text
                    if !body.isEmpty {
                        PRCommentText(body) { index, checked in
                            Task { await session.setCheckbox(index, checked: checked) }
                        }
                    }
                }
            }
        }
        .padding(PRStyle.inset)
        .prCard()
    }

    /// Explain, Rewrite and Edit, in a row above the words, apart from them and from each other, so a tap meant for the
    /// text never lands on one. A description that opens on a heading has it at the row's start, where the row's empty
    /// room was (Jai's feedback, build 305). Rewrite and Edit ask first.
    private func descriptionActions(heading: String?) -> some View {
        HStack(spacing: compactViewport.usesTightHorizontalChrome ? Space.sm : Space.lg) {
            if let heading {
                Text((try? AttributedString(markdown: heading)) ?? AttributedString(heading))
                    .macTextSelection()
                    .font(.appFootnote.weight(.semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("pr-description-heading")
            } else {
                Spacer(minLength: 0)
            }
            if session.offersAsk {
                Button("Explain this PR", systemImage: AppIcon.explainPR.symbol) { session.explainPR() }
                    .accessibilityIdentifier("pr-explain")
            }
            if session.isRewriting {
                ProgressView()
                    .controlSize(.small)
                    .frame(minWidth: PRStyle.controlHeight, minHeight: PRStyle.controlHeight)
            } else if session.offersRewrite {
                Button("Rewrite description", systemImage: AppIcon.rewriteDescription.symbol) {
                    isConfirmingRewrite = true
                }
                .accessibilityIdentifier("pr-rewrite-description")
                .confirmationDialog(
                    "Rewrite the description with AI?", isPresented: $isConfirmingRewrite, titleVisibility: .visible
                ) {
                    Button("Rewrite description") { Task { await session.rewriteDescription() } }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("The AI writes a new Description section into a box. GitHub has it only when you tap Save.")
                }
            }
            Button("Edit description", systemImage: AppIcon.editDescription.symbol) { isConfirmingEdit = true }
                .accessibilityIdentifier("pr-edit-description")
                .confirmationDialog("Edit the description?", isPresented: $isConfirmingEdit, titleVisibility: .visible) {
                    Button("Edit description") { session.editDescription() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("It opens in a box. GitHub has your change only when you tap Save.")
                }
        }
        .buttonStyle(PRButtonStyle(.neutral, iconOnly: true))
    }

    @ViewBuilder private func entry(_ entry: PullRequestDetail.Entry) -> some View {
        switch entry {
        case let .comment(comment):
            card(id: comment.id, author: comment.author, date: comment.createdAt, state: nil, body: comment.body)
        case let .review(review):
            card(id: review.id, author: review.author, date: review.submittedAt, state: review.state, body: review.body)
        case let .thread(thread):
            PRThreadCard(
                thread: thread, isCollapsed: thread.isResolved != folds.isFlipped(thread.id),
                replyText: session.openText(for: .reply(thread: thread)),
                onToggle: { folds.toggle(thread.id) },
                reply: { try await session.send($0, to: .reply(thread: thread)) },
                setResolved: { try await session.setResolved($0, thread: thread) }
            )
            // A reply of the review not submitted yet, under the thread it answers.
            ForEach(session.pendingReplies(to: thread.id)) { reply in
                PRPendingCard(comment: reply, actions: PRPendingActions(session))
            }
        }
    }

    private func card(
        id: String, author: PullRequestDetail.Author?, date: Date?, state: String?, body: String
    ) -> some View {
        let isCollapsed = folds.isFlipped(id)
        return VStack(alignment: .leading, spacing: 0) {
            Button { folds.toggle(id) } label: {
                HStack(spacing: Space.sm) {
                    PRAuthorLine(author: author, date: date)
                    Spacer(minLength: 4)
                    if let badge = Self.badge(state) {
                        badge
                    }
                    PRChevron(isCollapsed: isCollapsed)
                }
                .padding(PRStyle.inset)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if !isCollapsed, !body.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    Divider()
                    PRCommentText(PRMarkdown.clean(body))
                        .padding(PRStyle.inset)
                }
                .transition(.cardFold)
            }
        }
        .prCard()
    }

    private static func badge(_ state: String?) -> StatusChip? {
        switch state {
        case "APPROVED": StatusChip(text: "Approved", tint: Color.toneGood)
        case "CHANGES_REQUESTED": StatusChip(text: "Changes requested", tint: Color.toneBad)
        case "DISMISSED": StatusChip(text: "Dismissed", tint: Color.inkQuiet)
        case "COMMENTED": StatusChip(text: "Reviewed", tint: Color.inkQuiet)
        default: nil
        }
    }
}

extension EnvironmentValues {
    /// Fixed reference clock instant for deterministic header rendering tests; `nil` reads the live clock.
    @Entry var prReferenceDate: Date?
}

private extension PRDescriptionView {
    var isMacPlatform: Bool {
        #if os(macOS)
            true
        #else
            false
        #endif
    }

    var isRegularHorizontalWidth: Bool {
        #if os(macOS)
            true
        #else
            sizeClass == .regular
        #endif
    }

    var showsTriageBarForLayout: Bool {
        HandednessPolicy.showsThumbTriageBar(
            isMac: isMacPlatform,
            isRegularWidth: isRegularHorizontalWidth,
            width: viewportSize.width,
            height: viewportSize.height
        )
    }

    var showsTriageBar: Bool {
        showsTriageBarForLayout
            && action == nil
            && session.openText(for: .description).wrappedValue == nil
    }

    var nextPullRequestAction: (() -> Void)? {
        guard opener?.nextPullRequest(after: session.ref) != nil else {
            return nil
        }
        return { _ = opener?.openNext(after: session.ref) }
    }

    var showsNextPRToolbarButton: Bool {
        HandednessPolicy.showsNextPRToolbarButton(
            isMac: isMacPlatform,
            isRegularWidth: isRegularHorizontalWidth,
            width: viewportSize.width,
            height: viewportSize.height,
            hasNextPR: nextPullRequestAction != nil
        )
    }

    @ViewBuilder var triageContainer: some View {
        #if os(macOS)
            // Below the page, not over it, as under the diff: safeAreaBar overlaps a scroll view's bottom there.
            VStack(spacing: 0) {
                page
                if let action {
                    composer(action)
                }
            }
            .background {
                if action != nil {
                    reviewViewportReader
                }
            }
        #else
            page
                .safeAreaBar(edge: .bottom) {
                    if let action {
                        composer(action)
                    } else if showsTriageBar {
                        thumbTriageBar
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .background {
                    if action != nil {
                        reviewViewportReader
                    }
                }
        #endif
    }

    #if os(iOS)
        var thumbTriageBar: some View {
            PRThumbTriageBar(
                session: session,
                detail: detail,
                onReviewChanges: reviewChanges,
                onApprove: {
                    withAnimation(AppMotion.fold) { action = .approve }
                },
                onNextPR: nextPullRequestAction
            )
        }
    #endif
}
