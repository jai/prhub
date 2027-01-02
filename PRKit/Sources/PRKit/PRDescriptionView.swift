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
    /// The open box's height, as last laid out: a change of it is the box growing or shrinking as its words do.
    @State private var boxHeight: CGFloat = 0
    @State private var reviewViewport: CGFloat = .greatestFiniteMagnitude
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
    private static let reviewBox = "review-box"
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
                // A link to one of this PR's comments, tapped here, in its diff or in Ask (jai/prhub#218); `initial`
                // for a PR opened by such a link, whose page is new.
                .onChange(of: session.linkedComment, initial: true) { _, linked in
                    if let linked {
                        show(linked, in: proxy)
                    }
                }
            #if os(iOS)
                // The keyboard's arrival is what covers a box that has just opened, Post and all. The keyboard has
                // already moved the page, so the rest happens at once: a hardware key on an iPad swaps the keyboard
                // for its bar and back several times a second, and an animated scroll here overlapped the next
                // change. The app then never went idle again (jai/prhub#200).
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                    reveal(in: proxy, animated: false)
                }
            #endif
                // The next opening must be measured even when it has the same height and no keyboard.
                .onChange(of: action) {
                    if action == nil {
                        boxHeight = 0
                    }
                }
                // A box grows downwards with each line typed, under the keyboard, Post and all (the bug bash's
                // keyboard bug, 2026-11-10; 13 pt under on an iPhone in the test's picture). It is brought back whole.
                .onChange(of: boxHeight) { previous, height in
                    guard height > 0 else { return }
                    let grew = previous > 0 && height > previous
                    Task { @MainActor in reveal(in: proxy, grew: grew) }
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
        nonmutating set { session.descriptionReviewAction = newValue }
    }

    /// The whole of the box that is open, its buttons included, above the keyboard.
    private func reveal(in proxy: ScrollViewProxy, grew: Bool = false, animated: Bool = true) {
        var transaction = Transaction(animation: animated ? AppMotion.fold : nil)
        transaction.disablesAnimations = !animated
        withTransaction(transaction) {
            if action != nil {
                // Aligning to the bottom before the keyboard arrives can scroll away from the
                // review, then back again. Only move far enough to expose the whole box.
                // When typing makes the box taller than the available space, keep Send visible.
                #if os(iOS)
                    proxy.scrollTo(Self.reviewBox, anchor: grew ? .bottom : nil)
                #else
                    proxy.scrollTo(Self.reviewBox)
                #endif
            } else if session.openText(for: .description).wrappedValue != nil {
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
                    composer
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
        .onReviewViewportChange { reviewViewport = $0 }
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

    @ViewBuilder private var composer: some View {
        if let action {
            PRReviewComposer(
                session: session, action: action, showsPending: false,
                heightLimit: reviewViewport - 2 * PRStyle.inset
            ) {
                withAnimation(AppMotion.fold) { self.action = nil }
            }
            .padding(PRStyle.inset)
            .prCard()
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { boxHeight = $0 }
            // One box, whichever answer is chosen: switching keeps its words and the keyboard (jai/prhub#185).
            .id(Self.reviewBox)
            .transition(.fold)
        }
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

/// A link to one of the PR's comments, and the conversation's entries it can mark (jai/prhub#218).
private extension PRDescriptionView {
    /// The comment a link named, opened if folded, at the top of the page and marked. One this detail can't find (not
    /// among the comments read, or a detail stored before they carried GitHub's numbers) opens on GitHub.
    func show(_ linked: PRLinkedComment, in proxy: ScrollViewProxy) {
        session.linkedComment = nil
        guard let id = detail.entryID(for: linked.anchor) else {
            session.linkedEntryID = nil
            if let url = URL(string: "\(detail.url)#\(linked.anchor.fragment)") {
                PRPlatform.openExternally(url)
            }
            return
        }
        // Folded is a resolved thread left as it is, or anything else flipped.
        let isResolvedThread = detail.reviewThreads.nodes.contains { $0.id == id && $0.isResolved }
        let unfolds = isResolvedThread != folds.isFlipped(id)
        if unfolds {
            folds.toggle(id)
        }
        session.linkedEntryID = id
        // A jump, not an animation: the Ask sheet and its keyboard may be leaving at the same time (#208, #212).
        Task { @MainActor in
            await Task.yield()
            proxy.scrollTo(id, anchor: .top)
            guard unfolds else {
                return
            }
            // Again once the card has opened: at the foot of the page it grows past where the first jump could reach.
            try? await Task.sleep(for: .seconds(MotionTokens.fold))
            proxy.scrollTo(id, anchor: .top)
        }
    }

    @ViewBuilder func entry(_ entry: PullRequestDetail.Entry) -> some View {
        switch entry {
        case let .comment(comment):
            card(id: comment.id, author: comment.author, date: comment.createdAt, state: nil, body: comment.body)
                .linkedMark(session.linkedEntryID == comment.id)
                .id(comment.id)
        case let .review(review):
            card(id: review.id, author: review.author, date: review.submittedAt, state: review.state, body: review.body)
                .linkedMark(session.linkedEntryID == review.id)
                .id(review.id)
        case let .thread(thread):
            PRThreadCard(
                thread: thread, isCollapsed: thread.isResolved != folds.isFlipped(thread.id),
                replyText: session.openText(for: .reply(thread: thread)),
                onToggle: { folds.toggle(thread.id) },
                reply: { try await session.send($0, to: .reply(thread: thread)) },
                setResolved: { try await session.setResolved($0, thread: thread) }
            )
            .linkedMark(session.linkedEntryID == thread.id)
            .id(thread.id)
            // A reply of the review not submitted yet, under the thread it answers.
            ForEach(session.pendingReplies(to: thread.id)) { reply in
                PRPendingCard(comment: reply, actions: PRPendingActions(session))
            }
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
            page
        #else
            page
                .safeAreaBar(edge: .bottom) {
                    if showsTriageBar {
                        thumbTriageBar
                            .transition(.move(edge: .bottom).combined(with: .opacity))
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
                    withAnimation(AppMotion.fold) {
                        action = action == .approve ? nil : .approve
                    }
                },
                onNextPR: nextPullRequestAction
            )
        }
    #endif
}

private extension View {
    /// The comment a link showed, outlined in the accent as GitHub marks a linked comment (jai/prhub#218). The outline is
    /// an element of its own, so VoiceOver and a UI test find which comment it is on.
    func linkedMark(_ isLinked: Bool) -> some View {
        overlay {
            if isLinked {
                RoundedRectangle(cornerRadius: PRStyle.cardRadius, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: PRStyle.linkedMarkWidth)
                    .allowsHitTesting(false)
                    .accessibilityElement()
                    .accessibilityLabel("Linked comment")
                    .accessibilityIdentifier("pr-linked-comment")
            }
        }
    }
}
