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

    /// Where text starts: past the avatar, which grows with the text.
    private var textColumn: CGFloat {
        avatarSize + PrListGrid.gutter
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
                    .padding(.leading, textColumn)
                    .padding(.top, Space.sm)
                    .opacity(opacity)
            }
            if hasFoot {
                ForEach(askActivities, id: \.ref) { activity in
                    askLine(activity)
                        .transition(.fold)
                }
                ForEach(Array(item.tickets.enumerated()), id: \.offset) { _, ticket in
                    ticketLine(ticket)
                        .opacity(opacity)
                }
            }
        }
        .animation(AppMotion.fold, value: askActivities.map(\.ref))
        .padding(.horizontal, Space.lg)
        .padding(.top, Space.md)
        .padding(.bottom, hasFoot ? 0 : Space.md)
        .backgroundPreferenceValue(TicketLineBounds.self) { bounds in
            GeometryReader { proxy in
                if !bounds.isEmpty {
                    TicketRail(leading: 16 + avatarSize / 2, top: 12 + avatarSize / 2, ends: bounds.map { proxy[$0] })
                        .stroke(.separator, lineWidth: 1)
                }
            }
        }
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
        return pullRequestLink(pullRequest, leavesStateColumn: review != nil)
            .overlay(alignment: .topTrailing) {
                if let review, let ref {
                    reviewButton(id: "pr-row-review-\(ref.repo)#\(ref.number)", review)
                }
            }
            .contextMenu {
                if let url {
                    menu(pullRequest, url: url, review: review)
                }
            }
    }

    /// The Review shortcut, in the state column under the state: the PR with its diff on top and its key lines open.
    private func reviewButton(id: String, _ review: @escaping () -> Void) -> some View {
        Button(action: review) {
            Image(systemName: AppIcon.reviewChanges.symbol)
                .font(.appCaption2.weight(.semibold))
                .foregroundStyle(.tint)
                .frame(width: PrListGrid.state, height: PrListGrid.state)
                .background(Color.accentColor.opacity(PRStyle.toneGroundOpacity), in: .circle)
                .frame(width: PRStyle.rowHeight, height: PRStyle.rowHeight)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.top, PrListGrid.state)
        .padding(.trailing, (PrListGrid.state - PRStyle.rowHeight) / 2)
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

    private func pullRequestLink(_ pullRequest: PRListPullRequest, leavesStateColumn: Bool) -> some View {
        let opacity = pullRequest.isDecidedByJai(since: sentAt) ? PrListGrid.fadedOpacity : 1
        let underTitle = leavesStateColumn ? PrListGrid.state + Space.sm : 0
        return PrListLink(url: pullRequest.url, onOpen: { onOpen(pullRequest) }, content: {
            HStack(alignment: .top, spacing: PrListGrid.gutter) {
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
                        PrStateIcon(state: pullRequest.listState)
                            .padding(.vertical, -Space.xxs)
                    }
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
        HStack(alignment: .top, spacing: PrListGrid.gutter) {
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
                        if ticket.url.flatMap(PrListLinks.openable) != nil {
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

    /// The PR's chat at work or answered, on the rail as a ticket is: the whole line opens the PR with its chat.
    private func askLine(_ activity: PRAskActivity) -> some View {
        PRAskLine(activity: activity, now: now) { askLines.open(activity.ref) }
            .anchorPreference(key: TicketLineBounds.self, value: .bounds) { [$0] }
            .padding(.leading, textColumn + PrListGrid.ticketStep)
    }

    /// The key, the title in what room is left, and where the ticket stands. The whole line opens the ticket.
    private func ticketLine(_ ticket: PRListTicket) -> some View {
        TicketLink(ticket: ticket) {
            TicketLine(ticket: ticket, reportsRailAnchor: true)
                .padding(.vertical, Space.sm)
                .frame(minHeight: PRStyle.rowHeight)
                .contentShape(.rect)
        }
        .padding(.leading, textColumn + PrListGrid.ticketStep)
    }
}

/// Each ticket line's bounds, top to bottom.
struct TicketLineBounds: PreferenceKey {
    static let defaultValue: [Anchor<CGRect>] = []

    static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
        value += nextValue()
    }
}

/// The line from the first avatar down to the last ticket, turning right to stop just short of each ticket's mark.
private struct TicketRail: Shape {
    let leading: CGFloat
    let top: CGFloat
    let ends: [CGRect]
    private static let gap: CGFloat = 4

    func path(in _: CGRect) -> Path {
        var path = Path()
        guard let last = ends.map(\.midY).max() else {
            return path
        }
        path.move(to: CGPoint(x: leading, y: top))
        path.addLine(to: CGPoint(x: leading, y: last))
        for end in ends {
            path.move(to: CGPoint(x: leading, y: end.midY))
            path.addLine(to: CGPoint(x: end.minX - Self.gap, y: end.midY))
        }
        return path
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
