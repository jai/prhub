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
        @State private var layoutGeometry: PRLayoutGeometry = .unfoldedLandscape
        @State private var columns = NavigationSplitViewVisibility.all
        @State private var showsTrailingQueue = true
        @State private var isShowingOverlayQueue = false

        var body: some View {
            Group {
                if layoutGeometry.focusesOpenPRWithOverlayQueue {
                    unfoldedPortraitLayout
                } else {
                    unfoldedLandscapeSplit
                }
            }
            .onGeometryChange(for: PRLayoutGeometry.self) { proxy in
                PRLayoutGeometry.classify(
                    isRegularWidth: true,
                    width: proxy.size.width,
                    height: proxy.size.height
                )
            } action: { nextGeometry in
                guard layoutGeometry != nextGeometry else {
                    return
                }
                withAnimation(AppMotion.fold) {
                    layoutGeometry = nextGeometry
                    if nextGeometry.keepsPermanentSplit {
                        isShowingOverlayQueue = false
                        columns = navigation.showsDiff ? .detailOnly : .all
                        showsTrailingQueue = !navigation.showsDiff
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityValue("\(handedness.rawValue):\(layoutGeometry.rawValue)")
            .accessibilityIdentifier("pr-split-view")
            .onChange(of: navigation.showsDiff, initial: true) { _, showsDiff in
                withAnimation(AppMotion.fold) {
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
                .accessibilityIdentifier("pr-portrait-queue")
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
                            .accessibilityIdentifier("pr-portrait-queue-overlay")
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
        }

        private var trailingQueueSplit: some View {
            GeometryReader { proxy in
                let sidebarWidth = HandednessPolicy.splitSidebarWidth(in: proxy.size.width)
                HStack(spacing: 0) {
                    detailPane(queueToggle: .trailingColumn)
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
                .padding(.top, PRStyle.rowHeight + Space.sm)
                .background(Color.groundPage.ignoresSafeArea())
            }
        }

        private enum QueueToggleMode {
            case none
            case overlay
            case trailingColumn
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
            return PRsList(model: model, navigation: navigation, selected: navigation.selected?.ref)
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
                .accessibilityIdentifier("pr-split-queue-pane")
        }

        private func detailPane(queueToggle: QueueToggleMode) -> some View {
            NavigationStack(path: $navigation.detailRoutes) {
                Group {
                    if let session = navigation.selected {
                        PRScreen(session: session)
                    } else {
                        ContentUnavailableView(
                            "No PR open", systemImage: AppIcon.openPullRequest.symbol,
                            description: Text("Pick one from the list.")
                        )
                    }
                }
                .toolbar {
                    if queueToggle == .overlay {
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
                    } else if queueToggle == .trailingColumn {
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
                .reviewToast(model)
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
            .accessibilityIdentifier("pr-split-detail-pane")
        }
    }
#endif
