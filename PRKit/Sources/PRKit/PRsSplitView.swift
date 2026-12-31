#if os(iOS)
    import PRKitCore
    import PRKitDesign
    import SwiftUI

    /// Adaptive regular-width container for unfolded iPhone Duo and iPad:
    /// - **Unfolded Portrait** (~740–899pt, taller than wide): keeps an open PR focused as a spacious single reading
    ///   and diff view with a collapsible overlay PR Queue drawer, so medium portrait canvases never feel cramped.
    /// - **Unfolded Landscape / Wide** (>= 900pt, or landscape >= 840pt): auto-expands permanent side-by-side PR Queue
    ///   + live PR Detail split-pane review, mirrored cleanly by `Handedness` (PR Detail on the trailing/right pane
    ///   for right-handed, leading/left pane for left-handed).
    /// Transitions smoothly across rotation and fold/unfold without losing the selected PR or scroll position.
    struct PRsSplitView: View {
        let model: PRsModel
        @Bindable var navigation: PRNavigation
        @Environment(\.handedness) private var handedness
        @Environment(\.horizontalSizeClass) private var sizeClass
        @State private var layoutGeometry: PRLayoutGeometry = .compact
        @State private var hasSettledGeometry = false
        @State private var columns = NavigationSplitViewVisibility.all
        @State private var showsTrailingQueue = true
        @State private var isShowingOverlayQueue = false
        /// A new identity for the left-handed detail stack each time a diff closes (`trailingQueueSplit`).
        @State private var detailStackGeneration = 0

        var body: some View {
            Group {
                if layoutGeometry.keepsPermanentSplit {
                    unfoldedLandscapeSplit
                } else {
                    unfoldedPortraitLayout
                }
            }
            .onGeometryChange(for: PRLayoutGeometry.self) { proxy in
                PRLayoutGeometry.classify(
                    isRegularWidth: sizeClass == .regular,
                    width: proxy.size.width,
                    height: proxy.size.height
                )
            } action: { nextGeometry in
                navigation.keepsPermanentSplit = nextGeometry.keepsPermanentSplit
                let apply = {
                    layoutGeometry = nextGeometry
                    if nextGeometry.keepsPermanentSplit {
                        isShowingOverlayQueue = false
                        columns = navigation.showsDiff ? .detailOnly : .all
                        showsTrailingQueue = !navigation.showsDiff
                    }
                }
                guard hasSettledGeometry else {
                    hasSettledGeometry = true
                    if layoutGeometry != nextGeometry {
                        apply()
                    }
                    return
                }
                guard layoutGeometry != nextGeometry else {
                    return
                }
                withAnimation(AppMotion.fold) {
                    apply()
                }
            }
            .onChange(of: navigation.reselectionToken) { _, _ in
                if layoutGeometry.keepsPermanentSplit {
                    if !navigation.showsDiff {
                        withAnimation(AppMotion.fold) {
                            columns = .all
                            showsTrailingQueue = true
                        }
                    }
                } else if isShowingOverlayQueue {
                    withAnimation(AppMotion.fold) {
                        isShowingOverlayQueue = false
                    }
                }
            }
            .onChange(of: navigation.showsDiff, initial: true) { showedDiff, showsDiff in
                withAnimation(AppMotion.fold) {
                    if showedDiff, !showsDiff {
                        detailStackGeneration &+= 1
                    }
                    columns = showsDiff ? .detailOnly : .all
                    showsTrailingQueue = !showsDiff
                }
            }
        }

        /// Medium regular portrait (~740–830pt): full-width Queue when nothing is open; focused full-width PR reading
        /// and diff once a PR is open, with a collapsible overlay Queue drawer on the queue's natural handedness edge.
        @ViewBuilder private var unfoldedPortraitLayout: some View {
            if navigation.selected == nil {
                NavigationStack {
                    queuePane(dividerEdge: .trailing, dismissOverlayOnSelect: false)
                }
            } else {
                detailPane(queueToggle: .overlay)
                    .sidePanel(
                        isPresented: isShowingOverlayQueue,
                        edge: handedness.oppositeEdge,
                        close: { withAnimation(AppMotion.fold) { isShowingOverlayQueue = false } },
                        panel: {
                            NavigationStack {
                                queuePane(
                                    dividerEdge: handedness == .left ? .leading : .trailing,
                                    dismissOverlayOnSelect: true
                                )
                            }
                        }
                    )
            }
        }

        @ViewBuilder private var unfoldedLandscapeSplit: some View {
            switch HandednessPolicy.splitPaneOrder(for: handedness) {
            case .queueLeadingDetailTrailing:
                leadingQueueSplit
            case .detailLeadingQueueTrailing:
                trailingQueueSplit
            }
        }

        private var leadingQueueSplit: some View {
            NavigationSplitView(columnVisibility: $columns) {
                queuePane(dividerEdge: .trailing, dismissOverlayOnSelect: false)
            } detail: {
                detailPane(queueToggle: .none)
            }
            .navigationSplitViewStyle(.balanced)
            // The split view keeps its own status bar inset after the diff hides the tabs.
            .ignoresSafeArea(.container, edges: navigation.diffOnShow?.barsHidden == true ? .top : [])
        }

        private var trailingQueueSplit: some View {
            GeometryReader { proxy in
                let sidebarWidth = HandednessPolicy.splitSidebarWidth(in: proxy.size.width)
                HStack(spacing: 0) {
                    // iPadOS picks the bar that hosts the floating PRs | Search | Settings pill when its stack pushes
                    // or pops: a bar as wide as the window qualifies, one beside the queue does not. The diff hides
                    // the queue, so popping it makes this bar the host, and the host keeps a hole for the pill when
                    // the queue comes back: at 672 pt that left no room for the title, and every button went into "…"
                    // (jai/prhub#79). A new stack starts as no host; the PR keeps its scroll through its session.
                    detailPane(queueToggle: .trailingColumn)
                        .id(detailStackGeneration)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if showsTrailingQueue {
                        NavigationStack {
                            queuePane(dividerEdge: .leading, dismissOverlayOnSelect: false)
                                .inlineNavigationTitle()
                        }
                        .frame(width: sidebarWidth)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                // Physically shift both NavigationStacks below the floating iPadOS/Duo top TabView pill so the left
                // detail pane's title and toolbar never collide with PRs | Search | Settings.
                .safeAreaPadding(.top, navigation.diffOnShow?.barsHidden == true ? 0 : PRStyle.rowHeight + Space.sm)
                .background(Color.groundPage.ignoresSafeArea())
            }
        }

        private enum QueueToggleMode {
            case none
            case overlay
            case trailingColumn
        }

        private var isQueueVisible: Bool {
            guard layoutGeometry.keepsPermanentSplit else {
                return true
            }
            return switch HandednessPolicy.splitPaneOrder(for: handedness) {
            case .queueLeadingDetailTrailing: columns != .detailOnly
            case .detailLeadingQueueTrailing: showsTrailingQueue
            }
        }

        private func queuePane(dividerEdge: Alignment, dismissOverlayOnSelect: Bool) -> some View {
            let replacing = PRStack(
                show: { next in
                    withAnimation(AppMotion.swap) { navigation.routes = next }
                    if dismissOverlayOnSelect {
                        withAnimation(AppMotion.fold) { isShowingOverlayQueue = false }
                    }
                },
                back: { navigation.routes = [] },
                backFromPullRequest: { navigation.routes = [] },
                leaveDiff: { navigation.routes = [] }
            )
            return PRsList(
                model: model, navigation: navigation, selected: navigation.selected?.ref, isListVisible: isQueueVisible
            )
            // The app's readable width is the window's; a split column is narrower than it.
            .contentMargins(.horizontal, 0, for: .scrollContent)
            .opensPullRequestLinks(
                on: replacing,
                nextInQueue: { ref in navigation.nextPR(after: ref, fallbackRows: model.rows) },
                replaceWithPullRequest: { routes in
                    withAnimation(AppMotion.swap) { navigation.routes = routes }
                }
            )
            .sidebarSurface(dividerEdge: dividerEdge)
        }

        private func detailPane(queueToggle: QueueToggleMode) -> some View {
            let hostsReviewToast = navigation.selected != nil || !isQueueVisible
            return NavigationStack(path: $navigation.detailRoutes) {
                detailRoot(queueToggle: queueToggle)
                    .reviewToast(
                        model,
                        isVisible: hostsReviewToast && navigation.selected?.isShowingAsk != true,
                        isPrimaryHost: hostsReviewToast
                    )
                    .showsPullRequests()
            }
            .readableContentWidth()
            .opensPullRequestLinks(
                on: .routes($navigation.routes),
                nextInQueue: { ref in navigation.nextPR(after: ref, fallbackRows: model.rows) },
                replaceWithPullRequest: { routes in
                    withAnimation(AppMotion.swap) { navigation.routes = routes }
                }
            )
        }

        @ViewBuilder private func detailRoot(queueToggle: QueueToggleMode) -> some View {
            let content = Group {
                if let session = navigation.selected {
                    PRScreen(session: session)
                } else {
                    ContentUnavailableView(
                        "No PR open", systemImage: AppIcon.openPullRequest.symbol,
                        description: Text("Pick one from the list.")
                    )
                }
            }
            switch queueToggle {
            case .none:
                content
            case .overlay:
                content.toolbar {
                    ToolbarItem(placement: handedness == .left ? .topBarTrailing : .topBarLeading) {
                        Button {
                            withAnimation(AppMotion.fold) { isShowingOverlayQueue.toggle() }
                        } label: {
                            Label(
                                isShowingOverlayQueue ? "Hide PR queue" : "Show PR queue",
                                systemImage: handedness == .left ? AppIcon.details.symbol : AppIcon.sidebarLeft.symbol
                            )
                        }
                        .accessibilityIdentifier("pr-split-queue-toggle")
                    }
                    .duoHighPriority()
                }
            case .trailingColumn:
                content.toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            withAnimation(AppMotion.fold) { showsTrailingQueue.toggle() }
                        } label: {
                            Label(
                                showsTrailingQueue ? "Hide PR queue" : "Show PR queue",
                                systemImage: AppIcon.details.symbol
                            )
                        }
                        .accessibilityIdentifier("pr-split-queue-toggle")
                    }
                    .duoLowPriority()
                }
            }
        }
    }
#endif
