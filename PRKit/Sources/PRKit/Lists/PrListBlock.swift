import PRKitCore
import PRKitDesign
import SwiftUI

/// One item of a list, across the whole width, led by its PRs: each a row that opens the PR, then the agent's note, then the
/// ticket, hanging off a line from the avatar. An item with no PR leads with its ticket. DESIGN.md is the contract.
public struct PrListBlock: View {
    public let item: PRListItem
    /// Where the block is in the list, for its folds.
    public let id: String
    /// When the agent sent this version of the list: only what Jai decided after it fades a row.
    public let sentAt: Date
    public let now: Date
    public var format = ThreadTimeFormat()
    /// When Jai opened each PR here, by `PullRequest.key`.
    public var opened: [String: Date] = [:]
    public var onOpen: (PRListPullRequest) -> Void = { _ in }
    public let folds: FoldSet
    /// Set where PR links push PR screens (`opensPullRequestLinks`): then a PR row has the Review shortcut.
    @Environment(\.pullRequestOpener) private var opener
    @Environment(\.rowSwipeActions) private var swipeActions
    @Environment(\.openURL) private var openURL
    @Environment(\.askLines) private var askLines
    @Environment(\.prInStackGroup) private var inStackGroup
    @Environment(\.compactViewport) private var compactViewport
    @AppStorage(ticketWarningLabelsIn: nil) private var warningLabels

    public init(
        item: PRListItem, id: String, sentAt: Date, now: Date, format: ThreadTimeFormat = ThreadTimeFormat(),
        opened: [String: Date] = [:], onOpen: @escaping (PRListPullRequest) -> Void = { _ in }, folds: FoldSet
    ) {
        self.item = item
        self.id = id
        self.sentAt = sentAt
        self.now = now
        self.format = format
        self.opened = opened
        self.onOpen = onOpen
        self.folds = folds
    }

    #if os(macOS)
        private var avatarSize: CGFloat {
            PrListGrid.avatar * MacTextSize.layoutScale
        }
    #else
        @ScaledMetric(relativeTo: .subheadline) private var avatarSize = PrListGrid.avatar
    #endif

    private var gutter: CGFloat {
        compactViewport.usesTightHorizontalChrome ? Space.sm : PrListGrid.gutter
    }

    /// Where text starts: past the avatar, which grows with the text.
    private var textColumn: CGFloat {
        avatarSize + gutter
    }

    private var footIndent: CGFloat {
        compactViewport.usesTightHorizontalChrome ? 0 : textColumn
    }

    private var hasFoot: Bool {
        !item.pullRequests.isEmpty && (!item.tickets.isEmpty || !askActivities.isEmpty)
    }

    /// The live Ask AI chats of the block's PRs, in their order: each a line on the rail, above the tickets.
    private var askActivities: [PRAskActivity] {
        item.pullRequests.compactMap { pullRequest in
            PrListLinks.openable(pullRequest.url).flatMap(PRLink.init(url:)).flatMap { askLines.activities[$0.ref] }
        }
    }

    public var body: some View {
        let opacity = item.isDecidedByJai(since: sentAt) ? PrListGrid.fadedOpacity : 1
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(item.pullRequests.enumerated()), id: \.offset) { index, pullRequest in
                pullRequestRow(pullRequest)
                    .padding(.top, index == 0 ? 0 : Space.lg)
            }
            if item.pullRequests.isEmpty {
                ticketRow
            }
            if let note = item.note {
                PrListNote(text: note, id: id, folds: folds)
                    .padding(.leading, footIndent)
                    .padding(.top, Space.sm)
                    .opacity(opacity)
            }
            if hasFoot {
                VStack(alignment: .leading, spacing: Space.xs) {
                    ForEach(askActivities, id: \.ref) { activity in
                        askLine(activity)
                            .transition(.fold)
                    }
                    ForEach(Array(item.tickets.enumerated()), id: \.offset) { _, ticket in
                        ticketLine(ticket)
                            .opacity(opacity)
                    }
                }
                .padding(.leading, footIndent)
                .padding(.top, compactViewport.isShortVertical ? Space.xs : Space.sm)
            }
        }
        .animation(AppMotion.fold, value: askActivities.map(\.ref))
        .padding(.horizontal, compactViewport.usesTightHorizontalChrome ? Space.md : Space.lg)
        .padding(.vertical, compactViewport.isShortVertical ? Space.sm : Space.md)
        .blockGround()
    }

    private func pullRequestRow(_ pullRequest: PRListPullRequest) -> some View {
        let url = PrListLinks.openable(pullRequest.url)
        let ref = url.flatMap(PRLink.init(url:))?.ref
        let review: (() -> Void)? = if let ref, let opener {
            { opener.review(ref) }
        } else {
            nil
        }
        let showsStateIcon = pullRequest.listState != .open || review == nil
        return pullRequestLink(pullRequest, showsStateIcon: showsStateIcon, leavesReviewSlot: review != nil)
            .overlay(alignment: .topTrailing) {
                if let review, let ref {
                    reviewButton(
                        id: "pr-row-review-\(ref.repo)#\(ref.number)",
                        belowState: showsStateIcon,
                        review
                    )
                }
            }
            .contextMenu {
                if let url {
                    menu(pullRequest, url: url, review: review)
                }
            }
    }

    /// Calm muted circular `+/-` diff shortcut chip: sits cleanly at top-trailing on open PRs without competing with
    /// semantic triage stripes, keeping a full 44 pt HIG tap target.
    private func reviewButton(id: String, belowState: Bool, _ review: @escaping () -> Void) -> some View {
        Button(action: review) {
            Image(systemName: AppIcon.reviewChanges.symbol)
                .font(.appCaption2.weight(.semibold))
                .foregroundStyle(Color.inkQuiet)
                .frame(width: PRStyle.labelActionSize, height: PRStyle.labelActionSize)
                .background(Color.groundFill, in: .circle)
                .overlay {
                    Circle()
                        .strokeBorder(Color.line, lineWidth: PRStyle.hairline)
                        .allowsHitTesting(false)
                }
                .frame(width: PRStyle.rowHeight, height: PRStyle.rowHeight)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.top, belowState ? PrListGrid.state : (PRStyle.labelActionSize - PRStyle.rowHeight) / 2)
        .padding(.trailing, (PRStyle.labelActionSize - PRStyle.rowHeight) / 2)
        .accessibilityLabel("Review changes")
        .accessibilityIdentifier(id)
    }

    /// A long press: open it, review it, GitHub, its link, and whatever the row's swipe holds.
    @ViewBuilder private func menu(_ pullRequest: PRListPullRequest, url: URL, review: (() -> Void)?) -> some View {
        Button("Open", systemImage: AppIcon.openPullRequest.symbol) {
            onOpen(pullRequest)
            openURL(url)
        }
        .accessibilityIdentifier("pr-menu-open")
        if let review {
            Button("Review changes", systemImage: AppIcon.reviewChanges.symbol, action: review)
                .accessibilityIdentifier("pr-menu-review")
        }
        Button("Open in GitHub", systemImage: AppIcon.openInGitHub.symbol) { PRPlatform.openExternally(url) }
            .accessibilityIdentifier("pr-menu-github")
        Button("Copy link", systemImage: AppIcon.copyLink.symbol) { Pasteboard.copy(url.absoluteString) }
            .accessibilityIdentifier("pr-menu-copy")
        ForEach(swipeActions.filter(\.inMenu), id: \.id) { swipe in
            Button(
                swipe.title, systemImage: swipe.icon.symbol, role: swipe.tone == .destructive ? .destructive : nil,
                action: swipe.action
            )
        }
    }

    private func pullRequestLink(
        _ pullRequest: PRListPullRequest, showsStateIcon: Bool, leavesReviewSlot: Bool
    ) -> some View {
        let opacity = pullRequest.isDecidedByJai(since: sentAt) ? PrListGrid.fadedOpacity : 1
        let titleTrailing = (!showsStateIcon && leavesReviewSlot) ? PRStyle.labelActionSize + Space.sm : 0
        let underTitle = (showsStateIcon && leavesReviewSlot) ? PRStyle.labelActionSize + Space.sm : 0
        return PrListLink(url: pullRequest.url, onOpen: { onOpen(pullRequest) }, content: {
            HStack(alignment: .top, spacing: gutter) {
                VStack(spacing: Space.xs) {
                    PrAuthorAvatar(pullRequest: pullRequest)
                        .avatarGround()
                        .opacity(opacity)
                    if let due = pullRequest.pastSLA(now: now) {
                        PrPastSLAMark(due: due, now: now, format: format)
                    }
                }
                VStack(alignment: .leading, spacing: Space.xs) {
                    HStack(alignment: .top, spacing: Space.sm) {
                        title(item.title(of: pullRequest))
                        if showsStateIcon {
                            PrStateIcon(state: pullRequest.listState)
                                .padding(.vertical, -Space.xxs)
                                .accessibilityHidden(true) // The row's label starts with the state.
                        }
                    }
                    .padding(.trailing, titleTrailing)
                    .opacity(opacity)
                    metaRow(pullRequest)
                        .opacity(opacity)
                        .padding(.trailing, underTitle)
                    let signals = pullRequest.status.signalMarks
                    if !signals.isEmpty {
                        PrStatusMarks(marks: signals)
                            .opacity(opacity)
                            .padding(.trailing, underTitle)
                    }
                    if let changeRequest = pullRequest.resolvedChangeRequest {
                        PrChangeRequestBox(info: changeRequest, now: now, format: format)
                            .padding(.top, Space.xxs)
                            .padding(.trailing, signals.isEmpty ? underTitle : 0)
                    } else if let mark = pullRequest.jaiMark(openedAt: opened[pullRequest.key], now: now, format: format) {
                        PrJaiMarkLabel(mark: mark)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(.rect)
        })
        .accessibilityLabel { shown in
            Text(pullRequest.spokenLead)
            shown
        }
        .accessibilityIdentifier("list-pr-row")
    }

    private func title(_ text: String) -> some View {
        Text(text)
            .font(.appSubheadline.weight(.semibold))
            .foregroundStyle(Color.primary)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Non-stacked PRs draw `metaLine` unchanged. Stacked PRs place their compact stack position badge beside the meta
    /// line when both fit horizontally, and stack above it at large Dynamic Type sizes.
    @ViewBuilder private func metaRow(_ pullRequest: PRListPullRequest) -> some View {
        if let stack = pullRequest.stack {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                    PrStackBadge(stack: stack, isGrouped: inStackGroup)
                    metaLine(pullRequest)
                }
                VStack(alignment: .leading, spacing: Space.xs) {
                    PrStackBadge(stack: stack, isGrouped: inStackGroup)
                    metaLine(pullRequest)
                }
            }
        } else {
            metaLine(pullRequest)
        }
    }

    /// The name goes first, then the repository's front; the number and the age stay.
    private func metaLine(_ pullRequest: PRListPullRequest) -> some View {
        ViewThatFits(in: .horizontal) {
            metaText(pullRequest, showsAuthor: true)
                .fixedSize()
            // A bot's PR: what it came through goes before the person does.
            if pullRequest.requestedBy != nil {
                metaText(pullRequest, showsAuthor: true, showsVia: false)
                    .fixedSize()
            }
            metaText(pullRequest, showsAuthor: false)
                .truncationMode(.head)
        }
    }

    private func metaText(_ pullRequest: PRListPullRequest, showsAuthor: Bool, showsVia: Bool = true) -> some View {
        // Grey as a colour, not `.secondary`: inside the phone's borderless button that would be a paler tint.
        Text(item.metaLine(
            of: pullRequest, now: now, format: format, showsAuthor: showsAuthor, showsVia: showsVia
        ))
        .font(.appCaption)
        .foregroundStyle(Color.secondary)
        .lineLimit(1)
    }

    /// An item with no PR: the same places, with Linear's mark for the avatar and the key for the reference.
    @ViewBuilder private var ticketRow: some View {
        if let ticket = item.ticket {
            TicketLink(ticket: ticket) {
                ticketRowParts
            }
        } else {
            ticketRowParts
        }
    }

    private var ticketRowParts: some View {
        HStack(alignment: .top, spacing: gutter) {
            LinearMark(size: 22)
                .frame(width: avatarSize, height: avatarSize)
            VStack(alignment: .leading, spacing: Space.xs) {
                HStack(alignment: .top, spacing: Space.sm) {
                    title(item.ticket?.title ?? item.title ?? item.ticket?.key ?? "")
                    if let ticket = item.ticket {
                        LinearStateCircle(ticket: ticket)
                            .frame(height: PrListGrid.titleLine)
                    }
                }
                if let ticket = item.ticket {
                    HStack(spacing: Space.xs) {
                        Text(([ticket.key] + (ticket.found == true ? [ticket.ownerShortName] : []).compactMap(\.self)
                                + [ticket.stateText]).joined(separator: " · "))
                            .font(.appCaption)
                            .foregroundStyle(Color.secondary)
                            .lineLimit(1)
                        if ticket.openableURL != nil {
                            Image(AppIcon.openExternally)
                                .font(.appCaption2.weight(.semibold))
                                .foregroundStyle(Color.inkQuiet)
                                .accessibilityHidden(true)
                        }
                    }
                    let warnings = ticket.matchingWarningLabels(using: warningLabels)
                    if !warnings.isEmpty {
                        TicketWarningChips(ticketKey: ticket.key, warnings: warnings)
                    }
                }
            }
        }
        .contentShape(.rect)
    }

    /// The PR's chat at work or answered, in a clean nested pill inside the PR card.
    private func askLine(_ activity: PRAskActivity) -> some View {
        let shape = RoundedRectangle(cornerRadius: PRStyle.controlRadius, style: .continuous)
        return PRAskLine(activity: activity, now: now) { askLines.open(activity.ref) }
            .padding(.horizontal, Space.sm)
            .background(Color.groundFill, in: shape)
            .overlay {
                shape
                    .strokeBorder(Color.line, lineWidth: PRStyle.hairline)
                    .allowsHitTesting(false)
            }
    }

    /// Clean nested Linear issue pill inside the PR card without connector wires; keeps a 44 pt minimum tap target.
    private func ticketLine(_ ticket: PRListTicket) -> some View {
        let shape = RoundedRectangle(cornerRadius: PRStyle.controlRadius, style: .continuous)
        let warnings = ticket.matchingWarningLabels(using: warningLabels)
        return TicketLink(ticket: ticket, isInCard: true) {
            TicketLine(ticket: ticket)
                .padding(.horizontal, Space.sm)
                .padding(.vertical, Space.sm)
                .frame(minHeight: PRStyle.rowHeight)
                .contentShape(.rect)
        }
        .background(Color.groundFill)
        .clipShape(shape)
        .overlay {
            shape
                .strokeBorder(
                    warnings.isEmpty ? Color.line : Color.toneBad.opacity(PRStyle.disabledOpacity),
                    lineWidth: PRStyle.hairline
                )
                .allowsHitTesting(false)
        }
    }
}

/// Under the avatar of a review past its SLA: a red clock and how long ago it was due.
public struct PrPastSLAMark: View {
    public let due: Date
    public let now: Date
    public let format: ThreadTimeFormat

    public var body: some View {
        // swiftlint:disable:next design_space - the clock and its age read as one mark under the avatar
        VStack(spacing: 1) {
            Image(systemName: "clock.badge.exclamationmark.fill")
                .font(.appCaption)
            Text(format.age(due, now: now))
                .font(.appCaption2.weight(.semibold).monospacedDigit())
        }
        .foregroundStyle(Color.toneBad)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Past review SLA, due \(format.ago(due, now: now))")
        .accessibilityIdentifier("pr-past-sla")
    }
}
