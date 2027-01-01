import PRKitCore
import PRKitDesign
import SwiftUI

/// The PRs tab. Where it is narrow (a phone, Slide Over, a narrow Split View) a stack: the list, a PR pushed over it and
/// its diff over that. Where it is wide, the list beside the PR, and a diff takes the whole width. Both show
/// `PRNavigation`'s routes, so a change of width keeps what is open.
struct PRsView: View {
    let model: PRsModel
    @Bindable var navigation: PRNavigation
    let launchOptions: PRKitLaunchOptions
    #if os(iOS)
        @Environment(\.horizontalSizeClass) private var sizeClass
    #elseif os(macOS)
        @Environment(\.showsMacPRListBesideDetail) private var showsMacPRListBesideDetail
        @State private var macColumns = NavigationSplitViewVisibility.all
    #endif

    var body: some View {
        layout
        #if os(iOS)
            .onChange(of: sizeClass, initial: true) { _, next in
                if next != .regular {
                    navigation.keepsPermanentSplit = false
                }
            }
        #else
            .focusedSceneValue(\.nextPullRequestAction, macNextPullRequestAction)
        #endif
            .environment(\.askLines, PRAskLines(activities: model.askActivities.filter(\.value.showsOnListRow)) { [navigation] ref in
                navigation.opensAskOnArrival = ref
                navigation.pending = PRPendingOpen(link: PRLink(ref: ref), source: .list, pushed: nil)
            })
            .background {
                if let session = navigation.diffOnShow {
                    PRDiffShortcuts(session: session)
                }
            }
            .onChange(of: navigation.pending, initial: true) { _, pending in
                if let pending {
                    navigation.pending = nil
                    open(pending)
                }
            }
            .task {
                guard !launchOptions.isEmpty else {
                    return
                }
                try? await Task.sleep(for: .seconds(3))
                openBenchmark()
                if let ref = launchOptions.linkAfterOpening {
                    try? await Task.sleep(for: .seconds(2))
                    navigation.pending = PRPendingOpen(link: PRLink(ref: ref), source: .push, pushed: nil)
                }
            }
    }

    @ViewBuilder private var layout: some View {
        #if os(iOS)
            if sizeClass == .regular {
                PRsSplitView(model: model, navigation: navigation)
            } else {
                stack
            }
        #elseif os(macOS)
            if showsMacPRListBesideDetail {
                macSplit
            } else {
                stack
            }
        #else
            stack
        #endif
    }

    #if os(macOS)
        private var macSplit: some View {
            let isListVisible = macColumns != .detailOnly
            let detailHostsToast = navigation.selected == nil && !isListVisible
            return NavigationSplitView(columnVisibility: $macColumns) {
                PRsList(
                    model: model, navigation: navigation, selected: navigation.selected?.ref,
                    isListVisible: isListVisible
                )
                .opensPullRequestLinks(on: .replacing($navigation.routes))
                .navigationSplitViewColumnWidth(min: 280, ideal: 340, max: 420)
            } detail: {
                macStack {
                    ContentUnavailableView(
                        "No PR open", systemImage: AppIcon.openPullRequest.symbol,
                        description: Text("Pick one from the list.")
                    )
                    .reviewToast(model, isVisible: detailHostsToast, isPrimaryHost: detailHostsToast)
                    .showsPullRequests()
                }
            }
            .navigationSplitViewStyle(.balanced)
            .onChange(of: navigation.showsDiff, initial: true) { _, showsDiff in
                macColumns = showsDiff ? .detailOnly : .all
            }
        }

        private func macStack<Root: View>(@ViewBuilder root: () -> Root) -> some View {
            TabStack(path: $navigation.macPath, root: root)
                .opensPullRequestLinks(
                    on: .routes($navigation.routes),
                    nextInQueue: { ref in navigation.nextPR(after: ref, fallbackRows: model.rows) },
                    replaceWithPullRequest: { routes in
                        withAnimation(AppMotion.swap) { navigation.routes = routes }
                    }
                )
        }

        private var macNextPullRequestAction: MacNextPullRequestAction? {
            guard case let .pullRequest(session) = navigation.routes.last,
                  let nextRef = navigation.nextPR(after: session.ref, fallbackRows: model.rows)
            else {
                return nil
            }
            return MacNextPullRequestAction(target: nextRef) { [model, navigation] in
                let nextSession = model.session(for: nextRef, source: .list)
                withAnimation(AppMotion.swap) {
                    navigation.routes = PRRoute.opening(nextSession, showsDiff: false)
                }
            }
        }
    #endif

    private var stack: some View {
        #if os(macOS)
            macStack { stackRoot }
        #else
            TabStack(path: $navigation.routes) { stackRoot }
                .opensPullRequestLinks(
                    on: .routes($navigation.routes),
                    nextInQueue: { ref in navigation.nextPR(after: ref, fallbackRows: model.rows) },
                    replaceWithPullRequest: { routes in
                        withAnimation(AppMotion.swap) { navigation.routes = routes }
                    }
                )
        #endif
    }

    private var stackRoot: some View {
        PRsList(model: model, navigation: navigation, selected: nil)
            .returnedToOnMac(atRoot: navigation.routes.isEmpty)
            .showsPullRequests()
    }

    /// A link from a notification: there is no stack of its own to go back to, so it shows here, over nothing else.
    private func open(_ pending: PRPendingOpen) {
        let session = model.session(for: pending.link.ref, pushed: pending.pushed, source: pending.source)
        session.linkedComment = pending.link.comment.map(PRLinkedComment.init)
        navigation.routes = PRRoute.opening(session, showsDiff: pending.link.showsDiff)
        if navigation.opensAskOnArrival == pending.link.ref {
            navigation.opensAskOnArrival = nil
            session.openAsk()
        }
    }

    /// A benchmark or UI test's launch: the row, on its diff when `-prPage Diff` asks.
    private func openBenchmark() {
        guard let id = launchOptions.benchmarkRow, let row = model.rows.first(where: { $0.id == id }) else {
            return
        }
        #if DEBUG
            let showsDiff = UserDefaults.standard.string(forKey: "prPage") == "Diff"
        #else
            let showsDiff = false
        #endif
        navigation.routes = PRRoute.opening(model.session(for: row), showsDiff: showsDiff)
    }
}

#if os(macOS)
    private extension EnvironmentValues {
        @Entry var showsMacPRListBesideDetail = false
    }

    public extension PRKitRoot {
        /// Keeps the PR list beside the detail in a Mac window that has room for both.
        func macPRListBesideDetail() -> some View {
            environment(\.showsMacPRListBesideDetail, true)
        }
    }
#endif

/// The list of PRs: one row per PR, from the file on disk, and a tap opens it.
struct PRsList: View {
    let model: PRsModel
    let navigation: PRNavigation
    /// The PR open beside the list on a wide screen, marked in it.
    let selected: PullRequestRef?
    var isListVisible = true
    @Environment(\.pullRequestOpener) private var opener
    @Environment(\.openURL) private var openURL
    @Environment(\.askLines) private var askLines
    @State private var folds = FoldSet()
    /// `nil` until a filter is picked: then the model's default, which can follow the Worker.
    @AppStorage("prOrgFilter") private var savedOrgFilter: PROrgFilter?
    @AppStorage("prListPage") private var page = PRListPage.review
    @State private var isShowingFilter = false
    @AppStorage("prShowsMerged") private var showsMyMerged = false
    @AppStorage("prShowsMergedReviews") private var showsReviewedMerged = false
    @AppStorage("prListOrder") private var order = PRListOrder.sla
    @AppStorage("prListGrouping") private var grouping = PRListGrouping.none
    /// The pull to refresh's start, end and whether the list came back to rest (issue #55).
    @State private var refreshWatch = PRListRefreshWatch()
    /// Puts a list a refresh left pulled down back at rest.
    @State private var scrollPosition = ScrollPosition(edge: .top)
    @State private var hasRestoredScroll = false
    @State private var viewportSize: CGSize = .zero
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.duoVerticalToolbarEdge) private var verticalToolbarEdge
    @Environment(\.compactViewport) private var inheritedViewport
    #if os(macOS)
        @Environment(\.showsMacPRListBesideDetail) private var showsMacPRListBesideDetail
    #endif

    private var orgFilter: PROrgFilter {
        savedOrgFilter ?? model.orgDefault.filter(owners: model.orgs)
    }

    private var orgFilterBinding: Binding<PROrgFilter> {
        Binding(get: { orgFilter }, set: { savedOrgFilter = $0 })
    }

    private var liveRows: [PullRequestRow] {
        model.rows
            .filter { !model.removedRequests.contains($0.id) }
            .map { row in
                var updated = row.answered(model.localAnswers[row.id])
                let ref = PullRequestRef(repo: updated.repo, number: updated.number)
                if let localAt = model.localAskChats[ref.normalizedAskKey] {
                    updated = updated.withAskChat(at: localAt)
                }
                return updated
            }
    }

    private var showsActiveReviewsPage: Bool {
        model.configuration.isOn(.askAI) || liveRows.contains(where: \.isActiveReview)
    }

    private var effectivePage: PRListPage {
        !showsActiveReviewsPage && page == .active ? .review : page
    }

    private var pageBinding: Binding<PRListPage> {
        Binding(get: { effectivePage }, set: { page = $0 })
    }

    private func rows(on page: PRListPage) -> [PullRequestRow] {
        if showsMerged(on: page) {
            return (model.merged[page] ?? []).filter { orgFilter.shows($0) }
        }
        let filtered = liveRows.filter { page.holds($0) && orgFilter.shows($0) }
        if page == .active {
            return PRListPage.orderedActive(filtered)
        }
        return PRListPage.ordered(filtered, by: order)
    }

    /// Each page shows open PRs or, picked in the filter, merged ones: Jai's own on My PRs, the ones he reviewed on For
    /// review. Active reviews always lists open, unapproved PRs with an Ask AI chat.
    private func showsMerged(on page: PRListPage) -> Bool {
        switch page {
        case .review: showsReviewedMerged
        case .mine: showsMyMerged
        case .active: false
        }
    }

    private var showsMergedHere: Bool {
        showsMerged(on: effectivePage)
    }

    private var showsMergedBinding: Binding<Bool>? {
        switch effectivePage {
        case .review: $showsReviewedMerged
        case .mine: $showsMyMerged
        case .active: nil
        }
    }

    /// What the repo list offers: this page's repos in the chosen orgs, and any already picked.
    private var repoCounts: [String: Int] {
        var counts = Dictionary(orgFilter.repos.map { ($0, 0) }, uniquingKeysWith: { first, _ in first })
        for row in liveRows where effectivePage.holds(row) && orgFilter.showsOrg(of: row) {
            counts[row.repo, default: 0] += 1
        }
        return counts
    }

    private func askLines(for rows: [PullRequestRow], on page: PRListPage) -> PRAskLines {
        guard page == .active else {
            return askLines
        }
        var activities = askLines.activities
        for row in rows {
            let ref = PullRequestRef(repo: row.repo, number: row.number)
            if var live = model.askActivities[ref] {
                if live.updatedAt == nil {
                    live.updatedAt = row.askChatDate
                }
                activities[ref] = live
            } else {
                activities[ref] = PRAskActivity(ref: ref, phase: .active, updatedAt: row.askChatDate)
            }
        }
        return PRAskLines(activities: activities, open: askLines.open)
    }

    /// The fold animations are the rows', not the scroll view's: an animation on the scroll view also moves its insets,
    /// and one that runs as a pull to refresh ends (new rows, a banner going) leaves the spinner's gap open at the top.
    var body: some View {
        let hostsReviewToast = navigation.selected == nil && isListVisible
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Space.sm) {
                if let since = model.staleSince {
                    banner("Last checked GitHub \(since.formatted(.relative(presentation: .named)))")
                }
                // Offline, the host's banner already says why the list is not up to date.
                if let line = model.notUpToDateLine {
                    banner(line)
                }
                if let refused = model.lateRefusal {
                    Button { model.dismissLateRefusal() } label: {
                        Label {
                            Text(refused)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } icon: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .font(.appCaption)
                        .foregroundStyle(Color.toneBad)
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, listHorizontalMargin)
                    .padding(.top, compactViewport.isShortVertical ? Space.xs : Space.sm)
                    .accessibilityHint("Dismisses this")
                    .transition(.fold)
                }
                pagePicker
                if !orgFilter.repos.isEmpty {
                    repoFilterNote
                }
                let shownRows = rows(on: effectivePage)
                list(shownRows, on: effectivePage)
                    .environment(\.askLines, askLines(for: shownRows, on: effectivePage))
                if model.arrivingCount > 0, !model.rows.isEmpty {
                    arriving
                }
                if showsMergedHere, let error = model.mergedError[effectivePage] {
                    // Offline, the host's banner says why; the saved list shows, or this says when one will.
                    if model.network.isOnline {
                        banner("Merged PRs didn't load. \(error)")
                    } else if model.merged[effectivePage] == nil {
                        banner("Merged PRs show when you're back online.")
                    }
                }
            }
            .padding(.bottom, compactViewport.isShortVertical ? Space.md : Space.lg)
            .animation(AppMotion.fold, value: model.rows)
            .animation(AppMotion.fold, value: model.errorMessage)
            .animation(AppMotion.fold, value: model.network.isOnline)
            .animation(AppMotion.fold, value: model.lateRefusal)
            .animation(AppMotion.fold, value: orgFilter)
            .animation(AppMotion.fold, value: effectivePage)
            .animation(AppMotion.fold, value: model.merged)
            .animation(AppMotion.fold, value: showsMergedHere)
            .animation(AppMotion.fold, value: model.removedRequests)
            .animation(AppMotion.fold, value: model.localAnswers)
            .animation(AppMotion.fold, value: model.localAskChats)
            .animation(AppMotion.fold, value: order)
            .animation(AppMotion.fold, value: grouping)
            .animation(AppMotion.fold, value: model.isSyncing)
        }
        .background(Color.groundList)
        .environment(\.compactViewport, compactViewport)
        .onViewportSizeChange { viewportSize = $0 }
        .navigationTitle("PRs")
        .shortVerticalNavigationTitle(compactViewport.isShortVertical)
        .toolbar {
            ToolbarItem(placement: .primaryAction) { filterButton }
                .duoHighPriority()
        }
        .onChange(
            of: rows(on: effectivePage).map { PullRequestRef(repo: $0.repo, number: $0.number) },
            initial: true
        ) { _, refs in
            navigation.queueRefs = refs
        }
        .overlay {
            switch model.emptyState(
                on: effectivePage, showsMerged: showsMergedHere, pageIsEmpty: rows(on: effectivePage).isEmpty,
                hasAnyActiveReviews: liveRows.contains(where: \.isActiveReview)
            ) {
            case let .loading(arriving):
                ProgressView(arriving > 0 ? "Downloading \(arriving) PRs…" : "Loading PRs…")
                    .accessibilityIdentifier("pr-list-loading")
                    .transition(.opacity)
            case let .failed(stillDownloading, message):
                ContentUnavailableView(
                    stillDownloading ? "Downloading PRs" : "PRs didn't load", systemImage: "arrow.triangle.pull",
                    description: Text(message)
                )
            case let .noMerged(page):
                ContentUnavailableView(
                    "No merged PRs", systemImage: AppIcon.merged.symbol,
                    description: Text(
                        page == .mine
                            ? "None of your pull requests have been merged yet."
                            : "None of the pull requests you reviewed have been merged yet."
                    )
                )
                .transition(.opacity)
            case .noActiveReviews:
                ContentUnavailableView(
                    "No active reviews", systemImage: AppIcon.awaitingReply.symbol,
                    description: Text("Open, unapproved PRs you've asked AI about show up here.")
                )
                .accessibilityIdentifier("pr-active-reviews-empty")
                .transition(.opacity)
            case let .hint(hint):
                emptyHint(hint)
                    .transition(.opacity)
            case .filteredOut:
                ContentUnavailableView(
                    "No PRs", systemImage: "line.3.horizontal.decrease",
                    description: Text("None in the orgs and repos you picked.")
                )
            case nil:
                EmptyView()
            }
        }
        .scrollPosition($scrollPosition)
        .onChange(of: navigation.scrollToTopToken) { _, _ in
            navigation.listScrollOffsetY = 0
            withAnimation(AppMotion.fold) { scrollPosition.scrollTo(edge: .top) }
        }
        .refreshable { await pullToRefresh() }
        .onScrollGeometryChange(for: PRListScrollRest.self) { geometry in
            PRListScrollRest(offsetY: geometry.contentOffset.y, insetTop: geometry.contentInsets.top)
        } action: { _, rest in
            refreshWatch.geometry = rest
            if hasRestoredScroll {
                navigation.listScrollOffsetY = max(0, rest.offsetY + rest.insetTop)
            }
        }
        .onAppear {
            guard !hasRestoredScroll else {
                return
            }
            let saved = navigation.listScrollOffsetY
            if saved > 1 {
                scrollPosition.scrollTo(y: saved)
            }
            hasRestoredScroll = true
        }
        .onScrollPhaseChange { _, phase in
            refreshWatch.scrolled(to: PRRefreshScrollState(phase))
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            refreshWatch.scene = phase
            if phase == .background, let event = refreshWatch.backgrounded() {
                model.onEvent(event)
            }
        }
        // Again when the network comes back, over the saved list.
        .task(id: "\(effectivePage.rawValue)-\(showsMergedHere)-\(model.network.isOnline)") {
            if showsMergedHere {
                await model.loadMerged(on: effectivePage)
            }
        }
        // Keep the review visible while scrolling without covering the page picker or any list rows.
        .safeAreaInset(edge: .top, spacing: 0) {
            PRReviewToastView(model: model, isVisible: hostsReviewToast, isPrimaryHost: hostsReviewToast)
                .frame(maxWidth: .infinity)
                .background(Color.groundList, ignoresSafeAreaEdges: [])
        }
    }

    /// A pull to refresh, watched (issue #55): when it starts and ends and how, and two seconds later whether the list
    /// is back at rest.
    private func pullToRefresh() async {
        let start = ContinuousClock.now
        let rowsBefore = model.rows.count
        model.onEvent(refreshWatch.began(rows: rowsBefore))
        let synced = await model.refresh(.pull)
        if showsMergedHere {
            await model.loadMerged(on: effectivePage)
        }
        let outcome = PRListRefreshOutcome(synced, isOnline: model.network.isOnline)
        await PullHold.wait(since: start) { [refreshWatch] in refreshWatch.scroll }
        model.onEvent(refreshWatch.ended(outcome, rowsBefore: rowsBefore, rowsAfter: model.rows.count))
        Task { @MainActor [refreshWatch, model] in
            try? await Task.sleep(for: PRListRefreshWatch.settle)
            if let event = refreshWatch.stuck(isLoading: model.isSyncing) {
                model.onEvent(event)
                withAnimation(AppMotion.fold) { scrollPosition.scrollTo(edge: .top) }
            }
        }
    }

    /// In the list, not the bar: it scrolls away with the first rows, so it costs no room while reading.
    /// The counts change in place: the list's fold animation would slide the segments' labels, so they take none.
    private var pagePicker: some View {
        let isTight = compactViewport.usesTightHorizontalChrome
        let reviewCount = count(
            showsReviewedMerged ? rows(on: .review).count : rows(on: .review).filter(\.isReviewRequest).count
        )
        let reviewFull = "\(showsReviewedMerged ? "Reviewed merged" : "For review")\(reviewCount)"
        let reviewTitle = isTight ? "\(showsReviewedMerged ? "Reviewed" : "Review")\(reviewCount)" : reviewFull
        let mineCount = count(rows(on: .mine).count)
        let mineFull = "\(showsMyMerged ? "My merged" : "My PRs")\(mineCount)"
        let mineTitle = isTight ? "\(showsMyMerged ? "Merged" : "Mine")\(mineCount)" : mineFull
        return Picker("List", selection: pageBinding) {
            Text(reviewTitle)
                .monospacedDigit()
                .accessibilityLabel(reviewFull)
                .tag(PRListPage.review)
            Text(mineTitle)
                .monospacedDigit()
                .accessibilityLabel(mineFull)
                .tag(PRListPage.mine)
            if showsActiveReviewsPage {
                let activeCount = count(rows(on: .active).count)
                #if os(macOS)
                    let activeFull = "Active reviews\(activeCount)"
                    let activeTitle = showsMacPRListBesideDetail && isTight ? "Active\(activeCount)" : activeFull
                    Text(activeTitle)
                        .monospacedDigit()
                        .accessibilityLabel(activeFull)
                        .tag(PRListPage.active)
                #else
                    Text("Active\(activeCount)")
                        .monospacedDigit()
                        .accessibilityLabel("Active reviews\(activeCount)")
                        .tag(PRListPage.active)
                #endif
            }
        }
        .pickerStyle(.segmented)
        .transaction { @Sendable transaction in transaction.animation = nil }
        .padding(.horizontal, listHorizontalMargin)
        .padding(.top, compactViewport.isShortVertical ? Space.xs : Space.sm)
        .accessibilityIdentifier("pr-list-page")
    }

    /// No count until the first list has come: a zero then would say there is nothing to review.
    private func count(_ count: Int) -> String {
        model.rows.isEmpty && model.isSyncing ? "" : " · \(count)"
    }

    /// Under the rows while a sync still has PRs on their way: each shows as it lands.
    private var arriving: some View {
        HStack(spacing: Space.sm) {
            ProgressView()
                .controlSize(.small)
            Text("Downloading \(model.arrivingCount) more PRs…")
                .font(.appCaption)
                .foregroundStyle(Color.secondary)
        }
        .padding(.horizontal, listHorizontalMargin)
        .padding(.top, compactViewport.isShortVertical ? Space.xs : Space.sm)
        .transition(.fold)
        .accessibilityIdentifier("pr-list-arriving")
    }

    /// A filter can hide most of a list, so it says so, and one tap undoes it.
    private var repoFilterNote: some View {
        Button {
            orgFilterBinding.wrappedValue.showAllRepos()
        } label: {
            let count = orgFilter.repos.count
            Text("\(count) repo\(count == 1 ? "" : "s") · Clear")
                .font(.appCaption)
                .foregroundStyle(Color.secondary)
                .padding(.horizontal, listHorizontalMargin)
                .frame(minHeight: 28)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("pr-repo-filter-clear")
    }

    private var filterButton: some View {
        let symbol = "line.3.horizontal.decrease.circle"
        let narrowed = !orgFilter.repos.isEmpty || showsMergedHere
        return Button("Filter", systemImage: narrowed ? "\(symbol).fill" : symbol) {
            isShowingFilter = true
        }
        .accessibilityIdentifier("pr-org-filter")
        .popover(isPresented: $isShowingFilter) {
            PRFilterPanel(
                orgs: model.orgs, repoCounts: repoCounts, filter: orgFilterBinding,
                showsMerged: showsMergedBinding, order: effectivePage == .review && !showsMergedHere ? $order : nil,
                grouping: $grouping
            )
            .environment(\.compactViewport, compactViewport)
            .presentationCompactAdaptation(.popover)
        }
    }
}

private extension PRsList {
    var compactViewport: PRCompactViewport {
        guard viewportSize.width > 0, viewportSize.height > 0 else {
            return inheritedViewport
        }
        return PRCompactViewport.measure(
            width: viewportSize.width,
            height: viewportSize.height,
            verticalToolbarEdge: verticalToolbarEdge
        )
    }

    var listHorizontalMargin: CGFloat {
        compactViewport.usesTightHorizontalChrome ? Space.sm : Space.lg
    }

    /// The host's words for a list GitHub left empty, and its link (`PRKitConfiguration.emptyHint`), or a spinner while
    /// the host checks them.
    func emptyHint(_ hint: PREmptyHint) -> some View {
        ContentUnavailableView {
            Label(hint.title, systemImage: "arrow.triangle.pull")
        } description: {
            Text(hint.message)
        } actions: {
            if hint.isChecking {
                ProgressView()
                    .accessibilityIdentifier("pr-empty-hint-checking")
            } else {
                Link(hint.linkTitle, destination: hint.link)
                    .buttonStyle(PRButtonStyle(.primary))
                    .environment(\.openURL, OpenURLAction { [model] url in
                        model.onEmptyHintLink(url)
                        openURL(url)
                        return .handled
                    })
                    .accessibilityIdentifier("pr-empty-hint-link")
            }
        }
    }

    func banner(_ text: String) -> some View {
        Text(text)
            .font(.appCaption)
            .foregroundStyle(Color.toneWaiting)
            .padding(.horizontal, listHorizontalMargin)
            .padding(.top, compactViewport.isShortVertical ? Space.xs : Space.sm)
    }

    /// Rows are `PrListBlock`s, as in Agents → Lists: a tap is a PR link, which `opensPullRequestLinks` pushes here.
    /// One `ForEach` across both sections, so a PR Jai has just reviewed slides down to Recently Reviewed.
    func list(_ rows: [PullRequestRow], on page: PRListPage) -> some View {
        ForEach(page.entries(rows, grouping: grouping)) { entry in
            switch entry {
            case let .header(title):
                PRSectionTitle(title)
                    .padding(.top, Space.sm)
            case let .row(row):
                rowView(row, asCard: true)
            case let .stack(_, _, stackRows):
                PRStackGroup(rows: stackRows, selected: selected) { row in
                    rowView(row, asCard: false)
                }
            }
        }
    }

    @ViewBuilder func rowView(_ row: PullRequestRow, asCard: Bool) -> some View {
        let ref = PullRequestRef(repo: row.repo, number: row.number)
        let block = PrListBlock(
            item: PRListItem(
                ticket: row.tickets?.first ?? row.ticket, moreTickets: Array(row.tickets?.dropFirst() ?? []),
                pullRequests: [row.listPullRequest], title: nil, note: nil
            ),
            id: row.id, sentAt: .now, now: .now, folds: folds
        )
        .notUpdated(model.notUpdated.contains(row.id))
        .environment(\.openURL, OpenURLAction { url in
            guard let link = PRLink(url: url), let opener else {
                openURL(url)
                return .handled
            }
            opener.open(link, source: .list)
            return .handled
        })
        PRSwipeRow(
            leading: opener.map { opener in
                PRSwipeAction(
                    title: "Review changes", icon: .reviewChanges, id: "pr-swipe-review", tone: .accent, inMenu: false
                ) { opener.review(ref, source: .list) }
            },
            trailing: row.isReviewRequest ? PRSwipeAction(
                title: row.status?.review == "approved" ? "Approved · Remove me" : "Remove me", icon: .dismiss,
                id: "pr-remove-request", tone: .destructive
            ) { model.removeReviewRequest(row) } : nil
        ) {
            if asCard {
                block.prListRow(
                    isSelected: selected == ref,
                    accentTone: row.listPullRequest.triageAccentTone(now: .now)?.color,
                    isFaded: row.isAnswered
                )
            } else {
                block
            }
        }
    }
}

/// Orgs on top, then the repos in them, each with how many PRs it holds on this page. A popover and not a menu: it
/// scrolls a long list, and the repos change the moment an org does. They come from rows already on the phone, so none
/// has to load.
struct PRFilterPanel: View {
    let orgs: [String]
    let repoCounts: [String: Int]
    @Binding var filter: PROrgFilter
    /// On My PRs only.
    var showsMerged: Binding<Bool>?
    /// On the open review list only: the other lists have no request times to order by.
    var order: Binding<PRListOrder>?
    @Binding var grouping: PRListGrouping
    @Environment(\.compactViewport) private var compactViewport

    private var repos: [String] {
        repoCounts.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let order {
                    PRSectionTitle("Sort").padding(.bottom, Space.xs)
                    ForEach(PRListOrder.allCases) { choice in
                        row(choice.title, isOn: order.wrappedValue == choice, id: "pr-sort-\(choice.rawValue)") {
                            order.wrappedValue = choice
                        }
                    }
                    Divider()
                        .padding(.vertical, Space.sm)
                }
                PRSectionTitle("Group").padding(.bottom, Space.xs)
                ForEach(PRListGrouping.allCases) { choice in
                    row(choice.title, isOn: grouping == choice, id: "pr-group-\(choice.rawValue)") {
                        grouping = choice
                    }
                }
                Divider()
                    .padding(.vertical, Space.sm)
                if let showsMerged {
                    PRSectionTitle("Show").padding(.bottom, Space.xs)
                    row("Open", isOn: !showsMerged.wrappedValue, id: "pr-filter-open") {
                        showsMerged.wrappedValue = false
                    }
                    row("Merged", isOn: showsMerged.wrappedValue, id: "pr-filter-merged") {
                        showsMerged.wrappedValue = true
                    }
                    Divider()
                        .padding(.vertical, Space.sm)
                }
                PRSectionTitle("Orgs").padding(.bottom, Space.xs)
                ForEach(orgs, id: \.self) { org in
                    row(org, isOn: filter.selected.contains(org), id: "pr-filter-org-\(org)") { filter.toggle(org) }
                }
                Divider()
                    .padding(.vertical, Space.sm)
                PRSectionTitle("Repos").padding(.bottom, Space.xs)
                row("All repos", isOn: filter.repos.isEmpty, id: "pr-filter-all-repos") { filter.showAllRepos() }
                ForEach(repos, id: \.self) { repo in
                    row(
                        name(of: repo), count: repoCounts[repo], isOn: filter.repos.contains(repo),
                        id: "pr-filter-repo-\(repo)"
                    ) { filter.toggleRepo(repo) }
                }
            }
            .padding(.vertical, Space.md)
        }
        .presentedScrollMargins()
        .prKitMacTextScaled()
        .frame(
            width: compactViewport.usesTightHorizontalChrome ? 276 : 300,
            height: compactViewport.isShortVertical ? 360 : 440
        )
    }

    /// A short name, unless two orgs are on and it could be either.
    private func name(of repo: String) -> String {
        filter.selected.count > 1 ? repo : String(repo.drop { $0 != "/" }.dropFirst())
    }

    private func row(
        _ title: String, count: Int? = nil, isOn: Bool, id: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: Space.sm) {
                // Drawn only on a picked row: a clear tick was still read out as "Selected" (hiding it from
                // accessibility did not take it out of a UI test's tree). The row's selected trait says it.
                ZStack {
                    if isOn {
                        Image(systemName: "checkmark")
                            .font(.appCaption.weight(.semibold))
                    }
                }
                .frame(width: 16)
                .accessibilityHidden(true)
                Text(title)
                    .font(.appFootnote)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                if let count {
                    Text("\(count)")
                        .font(.appCaption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, Space.lg)
            .frame(minHeight: 40)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}
