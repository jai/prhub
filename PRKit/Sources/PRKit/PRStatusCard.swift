import PRKitCore
import PRKitDesign
import SwiftUI

/// Checks, review and merge at a glance, with details that expand in the card.
struct PRStatusCard: View {
    let session: PRSession
    let detail: PullRequestDetail
    let folds: FoldSet
    @State private var isConfirmingMerge = false
    @Environment(\.compactViewport) private var compactViewport

    /// Reads the session's live detail directly via `@Observable` so status and reviewer updates always redraw
    /// immediately even when `LazyVStack` defers pushing a new `detail` value while a popover or sheet is presented.
    private var liveDetail: PullRequestDetail {
        session.content?.detail ?? detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !liveDetail.listedChecks.isEmpty {
                PRSelectableAction { folds.toggle("checks") } label: {
                    row(symbol: symbol, color: color, text: liveDetail.checksSummary, isCollapsed: !isOpen)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("checks-header")
                .accessibilityValue(isOpen ? "open" : "collapsed")
                if isOpen {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(liveDetail.checkGroups) { PRCheckLines(group: $0, folds: folds) }
                    }
                    .transition(.cardFold)
                }
                Divider()
            }
            reviewers
            Divider()
            mergeRow
        }
        .prCard()
        .confirmationDialog("Merge this PR?", isPresented: $isConfirmingMerge, titleVisibility: .visible) {
            Button(mergeTitle) { Task { await session.merge() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(session.title)
        }
    }

    /// PolicyBot's word decides, where the repo has it. GitHub's clean state alone is not an approval.
    private var isReadyToMerge: Bool {
        liveDetail.isReadyToMerge
    }

    private var mergeTitle: String {
        liveDetail.mergeActionTitle
    }

    @ViewBuilder private var mergeRow: some View {
        let status = merge
        if liveDetail.mergeState == "BLOCKED", liveDetail.state != "merged", liveDetail.state != "closed", !session.isMerged {
            let isOpen = folds.isFlipped("merge-block")
            PRSelectableAction { folds.toggle("merge-block") } label: {
                row(symbol: status.symbol, color: status.color, text: status.text, isCollapsed: !isOpen)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("merge-block-header")
            .accessibilityValue(isOpen ? "open" : "collapsed")
            if isOpen {
                VStack(alignment: .leading, spacing: Space.xs) {
                    mergeDetailLines(liveDetail.mergeBlockReasons)
                    let rules = liveDetail.mergeBranchRules
                    if !rules.isEmpty {
                        Text("Base branch rules")
                            .font(.appFootnote.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                            .padding(.top, Space.xs)
                        mergeDetailLines(rules)
                    }
                }
                .font(.appCaption)
                .foregroundStyle(Color.inkQuiet)
                .padding(.horizontal, PRStyle.inset)
                .padding(.bottom, PRStyle.listRowPadding)
                .transition(.cardFold)
            }
        } else {
            actionRow(symbol: status.symbol, color: status.color, text: status.text) {
                mergeAction
            }
        }
    }

    private func mergeDetailLines(_ lines: [String]) -> some View {
        #if os(macOS)
            Text(verbatim: lines.joined(separator: "\n"))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        #else
            ForEach(lines.indices, id: \.self) { index in
                Text(verbatim: lines[index])
                    .fixedSize(horizontal: false, vertical: true)
            }
        #endif
    }

    /// Nothing for a PR that is merged or closed: its row says so.
    @ViewBuilder private var mergeAction: some View {
        if liveDetail.state == "merged" || liveDetail.state == "closed" {
            EmptyView()
        } else if session.isMerged {
            Text("Merged")
                .font(.appFootnote.weight(.semibold))
                .foregroundStyle(Color.toneMerged)
        } else if liveDetail.mergeState == "BEHIND" {
            Button(session.isUpdatingBranch ? "Updating…" : "Update") { Task { await session.updateBranch() } }
                .buttonStyle(PRButtonStyle(.secondary))
                .disabled(session.isUpdatingBranch)
                .accessibilityIdentifier("update-branch")
        } else if isReadyToMerge {
            Button("Merge") { isConfirmingMerge = true }
                .buttonStyle(PRButtonStyle(.tinted))
                .tint(Color.toneGood)
                .accessibilityIdentifier("merge-pr")
        }
    }

    /// Who is on the review, as GitHub shows it. Nothing here counts them: that is PolicyBot's job.
    @ViewBuilder private var reviewers: some View {
        let current = liveDetail
        let people = session.shownReviewers(in: current)
        let canAdd = session.offersAddReviewer(in: current)
        let isOpen = folds.isFlipped("reviewers")
        if people.isEmpty, !isOpen {
            actionRow(symbol: review.symbol, color: review.color, text: review.text) {
                if canAdd {
                    PRAddReviewerButton(session: session, compact: true)
                }
            }
        } else {
            PRSelectableAction { folds.toggle("reviewers") } label: {
                row(symbol: review.symbol, color: review.color, text: review.text, isCollapsed: !isOpen)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("reviewers-header")
            if isOpen {
                VStack(alignment: .leading, spacing: 0) {
                    if people.isEmpty {
                        Text("No reviewers")
                            .font(.appCaption)
                            .foregroundStyle(Color.inkQuiet)
                            .padding(.horizontal, PRStyle.inset)
                            .padding(.vertical, PRStyle.listRowPadding)
                            .accessibilityIdentifier("pr-reviewers-none")
                    } else {
                        ForEach(people) { reviewer($0, in: current) }
                    }
                    if !session.reviewerEditing.isShowing, let problem = session.reviewerEditing.problem {
                        Text(problem)
                            .macTextSelection()
                            .font(.appCaption)
                            .foregroundStyle(Color.toneBad)
                            .padding(.horizontal, PRStyle.inset)
                            .padding(.vertical, Space.xs)
                            .accessibilityIdentifier("pr-reviewers-problem")
                            .transition(.cardFold)
                    }
                    let policyURL = current.policy?.url.flatMap(URL.init(string:))
                    if canAdd || policyURL != nil {
                        HStack(spacing: Space.sm) {
                            if canAdd {
                                PRAddReviewerButton(session: session, compact: false)
                            }
                            if let url = policyURL {
                                Button("PolicyBot details") { PRPlatform.openExternally(url) }
                                    .buttonStyle(PRButtonStyle(.plain))
                            }
                        }
                    }
                }
                .padding(.bottom, Space.xs)
                .transition(.cardFold)
            }
        }
    }

    private func reviewer(_ person: PullRequestDetail.Reviewer, in current: PullRequestDetail) -> some View {
        let state = reviewerStatus(for: person.state)
        let canRemove = session.canRemoveReviewer(person, in: current)
        let canReRequest = !person.isPending && !person.isTeam && session.offersAddReviewer(in: current)
        return HStack(spacing: Space.sm) {
            if person.isTeam {
                PRTeamAvatar()
            } else {
                PRAvatar(author: .init(login: person.login, avatarUrl: person.avatarUrl))
            }
            Text(person.login)
                .macTextSelection()
                .font(.appCaption)
                .lineLimit(1)
            Spacer(minLength: Space.xs)
            Text(state.text)
                .macTextSelection()
                .font(.appCaption)
                .foregroundStyle(.secondary)
            Image(systemName: state.symbol)
                .font(.appCaption)
                .foregroundStyle(state.color)
            if canRemove {
                reviewerRemoveControl(person)
            }
        }
        .padding(.horizontal, PRStyle.inset)
        .padding(.vertical, PRStyle.listRowPadding)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reviewer-row-\(person.requestTarget)")
        .contextMenu {
            if canRemove {
                Button(role: .destructive) {
                    session.removeReviewer(person)
                } label: {
                    Label("Remove reviewer", systemImage: AppIcon.close.symbol)
                }
            } else if canReRequest {
                Button {
                    session.addReviewer(PRRepoReviewers.Reviewer(login: person.login, avatarUrl: person.avatarUrl))
                } label: {
                    Label("Request review again", systemImage: AppIcon.addReviewer.symbol)
                }
            }
        }
    }

    private func reviewerStatus(for state: String) -> Status {
        switch state {
        case "APPROVED": Status(AppIcon.reviewApproved.symbol, Color.toneGood, "Approved")
        case "CHANGES_REQUESTED": Status(AppIcon.reviewChangesRequested.symbol, Color.toneBad, "Changes requested")
        case "COMMENTED": Status(AppIcon.reviewCommented.symbol, .secondary, "Commented")
        case "DISMISSED": Status(AppIcon.reviewDismissed.symbol, .secondary, "Dismissed")
        default: Status(AppIcon.reviewWaiting.symbol, Color.toneWaiting, "Waiting")
        }
    }

    @ViewBuilder
    private func reviewerRemoveControl(_ person: PullRequestDetail.Reviewer) -> some View {
        if session.isSendingReviewer(person.id) {
            ProgressView()
                .controlSize(.mini)
                .frame(width: Space.lg, height: Space.lg)
        } else {
            Button {
                session.removeReviewer(person)
            } label: {
                Image(AppIcon.close)
                    .font(.appCaption2.weight(.semibold))
                    .foregroundStyle(Color.inkQuiet)
                    .frame(width: Space.lg, height: Space.lg)
                    .background(Color.groundFill, in: Circle())
                    .contentShape(Circle().inset(by: -Space.sm))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(person.login)")
            .accessibilityIdentifier("remove-reviewer-\(person.requestTarget)")
        }
    }

    private var deciding: [PullRequestDetail.Check] {
        liveDetail.decidingChecks
    }

    private var failing: Int {
        deciding.filter { $0.state == "failure" }.count
    }

    private var pending: Int {
        deciding.filter { $0.state == "pending" }.count
    }

    var isOpen: Bool {
        folds.isFlipped("checks")
    }

    private var symbol: String {
        if deciding.isEmpty {
            return AppIcon.checksNone.symbol
        }
        return (failing > 0 ? AppIcon.checksFail : pending > 0 ? AppIcon.checksRunning : AppIcon.ok).symbol
    }

    private var color: Color {
        deciding.isEmpty ? .secondary : Color(failing > 0 ? "ToneBad" : pending > 0 ? "ToneWaiting" : "ToneGood")
    }

    private struct Status {
        let symbol: String
        let color: Color
        let text: String

        init(_ symbol: String, _ color: Color, _ text: String) {
            self.symbol = symbol
            self.color = color
            self.text = text
        }

        /// What a list says about the same thing, in the same words, symbol and colour.
        init(_ mark: PrStatusMark?) {
            self.init(mark?.symbol ?? AppIcon.unknown.symbol, mark?.tone.color ?? .secondary, mark?.text ?? "Unknown")
        }
    }

    /// People only: the Worker counts `.policy.yml`'s approvers where there is one, and PolicyBot's checks sit with
    /// the other checks.
    private var review: Status {
        typealias Review = PullRequestStatus.Review
        return switch liveDetail.reviewDecision {
        case "APPROVED": Status(Review.approved.mark)
        case "CHANGES_REQUESTED": Status(Review.changesRequested.mark)
        case "REVIEW_REQUIRED": Status(Review.required.mark)
        default: Status(AppIcon.reviewNotRequired.symbol, .secondary, "No review required")
        }
    }

    private var merge: Status {
        typealias Merge = PullRequestStatus.Merge
        switch liveDetail.state {
        case "merged": return Status(AppIcon.merged.symbol, Color.toneMerged, "Merged")
        case "closed": return Status(AppIcon.closed.symbol, .secondary, "Closed")
        default: break
        }
        return switch liveDetail.mergeState {
        case "CLEAN", "HAS_HOOKS": Status(Merge.clean.mark)
        case "BEHIND": Status(Merge.behind.mark)
        case "DIRTY": Status(Merge.conflicting.mark)
        case "BLOCKED": Status(Merge.blocked.mark)
        case "UNSTABLE": Status(AppIcon.mergeableFailing.symbol, Color.toneWaiting, "Mergeable with failing checks")
        default: Status(AppIcon.unknown.symbol, .secondary, "Merge state unknown")
        }
    }

    #if os(macOS)
        private var statusIconWidth: CGFloat {
            20 * MacTextSize.layoutScale
        }
    #else
        @ScaledMetric(relativeTo: .footnote) private var statusIconWidth: CGFloat = 20
    #endif

    private func row(symbol: String, color: Color, text: String, isCollapsed: Bool?) -> some View {
        let inset = compactViewport.usesTightHorizontalChrome ? Space.sm : PRStyle.inset
        return HStack(spacing: Space.sm) {
            Image(systemName: symbol)
                .font(.appFootnote)
                .foregroundStyle(color)
                .frame(width: statusIconWidth)
            Text(text).font(.appFootnote)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Space.xs)
            if let isCollapsed {
                PRChevron(isCollapsed: isCollapsed)
            }
        }
        .padding(.horizontal, inset)
        .padding(.vertical, compactViewport.isShortVertical ? Space.sm : PRStyle.inset)
        .contentShape(.rect)
    }

    private func actionRow(
        symbol: String,
        color: Color,
        text: String,
        @ViewBuilder trailing: () -> some View
    ) -> some View {
        let inset = compactViewport.usesTightHorizontalChrome ? Space.sm : PRStyle.inset
        let label = HStack(spacing: Space.sm) {
            Image(systemName: symbol)
                .font(.appFootnote)
                .foregroundStyle(color)
                .frame(width: statusIconWidth)
            Text(text)
                .macTextSelection()
                .font(.appFootnote)
                .fixedSize(horizontal: false, vertical: true)
        }
        let action = trailing()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.sm) {
                label
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: Space.xs)
                action
                    .fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: Space.xs) {
                label
                action
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, inset)
        .padding(.vertical, compactViewport.isShortVertical ? Space.sm : PRStyle.inset)
        .contentShape(.rect)
    }
}

/// One line of the checks: a single check, or a job's legs under one line that opens to them; a failing one opens by
/// itself.
struct PRCheckLines: View {
    let group: PullRequestDetail.CheckGroup
    let folds: FoldSet
    #if DEBUG && os(macOS)
        @State private var fixtureOpens = 0
        private var isSelectionFixture: Bool {
            ProcessInfo.processInfo.arguments.contains("-PRHubIssue193")
        }
    #endif

    var isOpen: Bool {
        folds.isFlipped("check-group:\(group.id)") != (group.state == "failure")
    }

    /// Skipped covers cancelled runs too: GitHub's overall state doesn't count them, so neither does the summary.
    private static func color(_ state: String) -> Color {
        switch state {
        case "failure": Color.toneBad
        case "pending": Color.toneWaiting
        case "skipped": .secondary
        default: Color.toneGood
        }
    }

    private static func symbol(_ state: String) -> String {
        switch state {
        case "failure": AppIcon.checksFail.symbol
        case "pending": AppIcon.checksRunning.symbol
        case "skipped": AppIcon.checkSkipped.symbol
        default: AppIcon.checksPass.symbol
        }
    }

    var body: some View {
        if group.isGroup {
            PRSelectableAction { folds.toggle("check-group:\(group.id)") } label: {
                checkLine(name: group.name, detail: group.detail, state: group.state, required: group.required) {
                    PRChevron(isCollapsed: !isOpen)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("check-group-\(group.name)")
            if isOpen {
                VStack(alignment: .leading, spacing: 0) {
                    if let job = group.job {
                        check(job, name: job.name)
                    }
                    ForEach(group.legs) { check($0.check, name: $0.label) }
                }
                .padding(.leading, Space.lg)
                .transition(.cardFold)
            }
        } else if let job = group.job {
            check(job, name: job.name, detail: group.detail)
        }
    }

    private func check(_ check: PullRequestDetail.Check, name: String, detail: String? = nil) -> some View {
        PRSelectableAction {
            if let url = check.url.flatMap(URL.init(string:)) {
                #if DEBUG && os(macOS)
                    // Count each attempted launch for the UI test, including a double launch.
                    if isSelectionFixture {
                        fixtureOpens += 1
                        return
                    }
                #endif
                PRPlatform.openExternally(url)
            }
        } label: {
            checkLine(name: name, detail: detail, state: check.state, required: check.required) {
                if check.url != nil {
                    Image(AppIcon.openExternally)
                        .font(.appCaption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func checkValue(_ state: String) -> String {
        #if DEBUG && os(macOS)
            if isSelectionFixture {
                return String(fixtureOpens)
            }
        #endif
        return state
    }

    /// A check's line: its state, its name, what tells it apart (quieter), whether it is required, and what a tap does.
    private func checkLine(
        name: String, detail: String?, state: String, required: Bool?, @ViewBuilder trailing: () -> some View
    ) -> some View {
        HStack(spacing: Space.sm) {
            Image(systemName: Self.symbol(state))
                .font(.appCaption)
                .foregroundStyle(Self.color(state))
            HStack(spacing: Space.xs) {
                Text(name)
                    .lineLimit(1)
                    .layoutPriority(1)
                if let detail {
                    Text(verbatim: "· \(detail)")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .font(.appCaption)
            if required != false {
                Image(AppIcon.required)
                    .font(.appCaption2)
                    .imageScale(.small)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            trailing()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            [name, detail, required == false ? nil : "required"].compactMap(\.self).joined(separator: ", ")
        )
        .accessibilityValue(checkValue(state))
        .padding(.horizontal, PRStyle.inset)
        .padding(.vertical, PRStyle.listRowPadding)
        .contentShape(.rect)
    }
}
