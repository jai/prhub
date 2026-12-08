import PRKitCore
import PRKitDesign
import SwiftUI

/// Full-text PR search screen shared by the iOS Search tab and the macOS Search window.
/// Queries the per-user Cloudflare D1 FTS5 index via `PRSearchModel` and opens any PR directly.
public struct PRSearchView: View {
    @Bindable private var model: PRSearchModel
    private let onOpen: (PullRequestRef) -> Void
    @Environment(\.duoVerticalToolbarEdge) private var verticalToolbarEdge
    @Environment(\.compactViewport) private var inheritedViewport
    #if os(iOS)
        @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    @State private var viewportSize: CGSize = .zero
    @State private var scrollPosition = ScrollPosition(edge: .top)
    private var scrollToTopToken = 0

    public init(model: PRSearchModel, onOpen: @escaping (PullRequestRef) -> Void) {
        self.model = model
        self.onOpen = onOpen
    }

    /// Scrolls the results list to the top whenever `trigger` changes (for example, re-tapping the Search tab at root).
    public func scrollToTop(on trigger: Int) -> Self {
        var view = self
        view.scrollToTopToken = trigger
        return view
    }

    private var compactViewport: PRCompactViewport {
        guard viewportSize.width > 0, viewportSize.height > 0 else {
            return PRCompactViewport(
                isOuterCompact: inheritedViewport.isOuterCompact,
                isTightHorizontal: inheritedViewport.isTightHorizontal || verticalToolbarEdge != nil,
                isShortVertical: inheritedViewport.isShortVertical
            )
        }
        return PRCompactViewport.measure(
            width: viewportSize.width,
            height: viewportSize.height,
            verticalToolbarEdge: verticalToolbarEdge
        )
    }

    private var isCompactRail: Bool {
        #if os(iOS)
            HandednessPolicy.usesCompactRailLayout(
                isCompactWidth: sizeClass == .compact,
                verticalToolbarEdge: verticalToolbarEdge
            )
        #else
            false
        #endif
    }

    private var usesTightHorizontal: Bool {
        compactViewport.usesTightHorizontalChrome || verticalToolbarEdge != nil
    }

    private var leadingContentPadding: CGFloat {
        guard usesTightHorizontal else {
            return Space.md
        }
        return HandednessPolicy.usesExtraRailClearance(edge: .leading, verticalToolbarEdge: verticalToolbarEdge)
            ? Space.md
            : Space.sm
    }

    private var trailingContentPadding: CGFloat {
        guard usesTightHorizontal else {
            return Space.md
        }
        return HandednessPolicy.usesExtraRailClearance(edge: .trailing, verticalToolbarEdge: verticalToolbarEdge)
            ? Space.md
            : Space.sm
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerControls
            Divider().overlay(Color.line)
            resultsArea
        }
        .background(Color.groundPage)
        .environment(\.compactViewport, compactViewport)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { nextSize in
            if viewportSize != nextSize {
                viewportSize = nextSize
            }
        }
        .navigationTitle("Search")
        .shortVerticalNavigationTitle(compactViewport.isShortVertical)
        .duoPrefersToolbarItems()
        .task { await model.loadIfNeeded() }
        .onChange(of: model.query) { _, _ in model.scheduleSearch() }
        .onChange(of: model.filter) { _, _ in model.scheduleSearch() }
    }

    private var headerControls: some View {
        let isShort = compactViewport.isShortVertical || verticalToolbarEdge != nil
        return VStack(alignment: .leading, spacing: isShort ? Space.xs : Space.sm) {
            searchField
            filterRow
            statusLine
        }
        .padding(.leading, leadingContentPadding)
        .padding(.trailing, trailingContentPadding)
        .padding(.vertical, isShort ? Space.xs : Space.sm)
        .background(Color.groundCard)
    }

    private var searchField: some View {
        let placeholder = usesTightHorizontal ? "Search PRs, repos, #number" : "Search title, repo, author, or #number"
        return HStack(spacing: Space.sm) {
            Image(AppIcon.search)
                .font(.appFootnote)
                .foregroundStyle(Color.inkQuiet)
                .accessibilityHidden(true)
            TextField(placeholder, text: $model.query)
                .font(.appFootnote)
                .foregroundStyle(Color.ink)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
            #if os(iOS)
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
            #endif
                .onSubmit { Task { await model.searchNow() } }
                .accessibilityIdentifier("prhub-search-field")
            if !model.query.isEmpty {
                Button {
                    model.clear()
                } label: {
                    Image(AppIcon.close)
                        .font(.appFootnote)
                        .foregroundStyle(Color.inkQuiet)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
                .accessibilityIdentifier("prhub-search-clear")
            }
        }
        .padding(.horizontal, Space.sm)
        .padding(.vertical, compactViewport.isShortVertical ? Space.xs : Space.sm)
        .background(Color.groundFill, in: RoundedRectangle(cornerRadius: PRStyle.controlRadius))
    }

    private var filterRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Space.xs) {
                ForEach(PRSearchFilter.allCases) { option in
                    let selected = model.filter == option
                    Button {
                        model.filter = option
                    } label: {
                        Text(option.title)
                            .font(.appFootnote.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? Color.onAccent : Color.ink)
                            .padding(.horizontal, ChipStyle.horizontal)
                            .padding(.vertical, Space.xs)
                            .background(
                                selected ? Color.accentColor : Color.groundFill,
                                in: RoundedRectangle(cornerRadius: PRStyle.controlRadius)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("prhub-search-filter-\(option.rawValue)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }

    private var statusLine: some View {
        ViewThatFits(in: .horizontal) {
            if !isCompactRail || verticalToolbarEdge == nil {
                HStack(spacing: Space.sm) {
                    statusLabel
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: Space.sm)
                    syncButton
                        .fixedSize(horizontal: true, vertical: false)
                }
            } else {
                HStack(spacing: Space.xs) {
                    statusLabel
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: Space.xs)
                    syncButton
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            VStack(alignment: .leading, spacing: Space.xs) {
                statusLabel
                syncButton
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var statusLabel: some View {
        Text(statusSummary)
            .font(.appCaption)
            .foregroundStyle(model.rateLimitedUntil != nil ? Color.toneWaiting : Color.inkQuiet)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("prhub-search-status")
    }

    private var syncButton: some View {
        Button {
            Task { await model.syncIndex() }
        } label: {
            HStack(spacing: Space.xs) {
                if model.isSyncing {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(AppIcon.refresh)
                }
                Text(model.isSyncing ? "Syncing…" : "Sync index")
                    .lineLimit(1)
            }
            .font(.appCaption.weight(.semibold))
            .foregroundStyle(Color.accentColor)
        }
        .buttonStyle(.plain)
        .disabled(model.isSyncing)
        .accessibilityIdentifier("prhub-search-sync")
    }

    private var statusSummary: String {
        if let until = model.rateLimitedUntil, until > Date() {
            return "\(model.indexedCount) PRs indexed · GitHub rate-limit pause until \(until.formatted(date: .omitted, time: .shortened))"
        }
        if model.isSyncing {
            return "\(model.indexedCount) PRs indexed · Backfilling recent PRs…"
        }
        return "\(model.indexedCount) PRs indexed"
    }

    @ViewBuilder private var resultsArea: some View {
        if let message = model.errorMessage, model.items.isEmpty {
            emptyState(
                title: "Search unavailable",
                icon: AppIcon.problem,
                detail: message,
                actionTitle: "Try again"
            ) {
                Task { await model.searchNow() }
            }
        } else if model.isLoading, !model.hasLoadedOnce {
            VStack(spacing: Space.sm) {
                ProgressView()
                Text("Searching PRs…")
                    .font(.appFootnote)
                    .foregroundStyle(Color.inkQuiet)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.items.isEmpty {
            emptyState(
                title: model.query.isEmpty ? "No indexed PRs yet" : "No matching PRs",
                icon: AppIcon.search,
                detail: model.query.isEmpty
                    ? "Tap Sync index to backfill your recent pull requests from GitHub."
                    : "Try a different keyword, author, repo, or #number.",
                actionTitle: model.query.isEmpty ? "Sync index" : "Clear search"
            ) {
                if model.query.isEmpty {
                    Task { await model.syncIndex() }
                } else {
                    model.clear()
                }
            }
        } else {
            ScrollView {
                LazyVStack(spacing: Space.sm) {
                    ForEach(model.items) { item in
                        PRSearchRow(item: item) {
                            onOpen(item.ref)
                        }
                    }
                }
                .padding(.leading, leadingContentPadding)
                .padding(.trailing, trailingContentPadding)
                .padding(.vertical, compactViewport.isShortVertical ? Space.sm : Space.md)
            }
            .scrollPosition($scrollPosition)
            .onChange(of: scrollToTopToken) { _, _ in
                withAnimation(AppMotion.fold) { scrollPosition.scrollTo(edge: .top) }
            }
            .accessibilityIdentifier("prhub-search-results")
        }
    }

    private func emptyState(
        title: String, icon: AppIcon, detail: String, actionTitle: String, action: @escaping () -> Void
    ) -> some View {
        VStack(spacing: Space.sm) {
            Image(icon)
                .font(.appTitle3.weight(.semibold))
                .foregroundStyle(Color.inkQuiet)
            Text(title)
                .font(.appSubheadline.weight(.semibold))
                .foregroundStyle(Color.ink)
            Text(detail)
                .font(.appFootnote)
                .foregroundStyle(Color.inkQuiet)
                .multilineTextAlignment(.center)
            Button(actionTitle, action: action)
                .font(.appFootnote.weight(.semibold))
                .foregroundStyle(Color.onAccent)
                .padding(.horizontal, Space.md)
                .padding(.vertical, Space.sm)
                .background(Color.accentColor, in: RoundedRectangle(cornerRadius: PRStyle.controlRadius))
                .buttonStyle(.plain)
        }
        .padding(Space.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct PRSearchRow: View {
    let item: PRSearchItem
    var now = Date.now
    var format = ThreadTimeFormat()
    let onTap: () -> Void
    @Environment(\.compactViewport) private var compactViewport

    var body: some View {
        let inset = compactViewport.usesTightHorizontalChrome ? Space.sm : PRStyle.inset
        Button(action: onTap) {
            HStack(alignment: .top, spacing: Space.sm) {
                Image(stateIcon)
                    .font(.appFootnote)
                    .foregroundStyle(stateTone)
                    .padding(.top, Space.xxs)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.xxs) {
                    HStack(spacing: Space.xs) {
                        Text("\(item.repo) #\(item.number)")
                            .font(.app(.caption, design: .monospaced))
                            .foregroundStyle(Color.inkQuiet)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: Space.xs)
                        Text(item.state.title)
                            .font(.appCaption2.weight(.semibold))
                            .foregroundStyle(stateTone)
                            .padding(.horizontal, ChipStyle.horizontal)
                            .padding(.vertical, ChipStyle.vertical)
                            .background(
                                stateTone.opacity(PRStyle.toneGroundOpacity),
                                in: RoundedRectangle(cornerRadius: PRStyle.controlRadius)
                            )
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Text(item.title)
                        .font(.appSubheadline.weight(.semibold))
                        .foregroundStyle(Color.ink)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                    HStack(spacing: Space.xs) {
                        Text(item.author)
                            .font(.appCaption)
                            .foregroundStyle(Color.inkQuiet)
                            .lineLimit(1)
                        if let date = item.updatedDate {
                            Text("·")
                                .font(.appCaption)
                                .foregroundStyle(Color.inkQuiet)
                            Text(format.ago(date, now: now))
                                .font(.appCaption)
                                .foregroundStyle(Color.inkQuiet)
                                .lineLimit(1)
                        }
                    }
                }
            }
            .padding(inset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.groundCard, in: RoundedRectangle(cornerRadius: PRStyle.cardRadius))
            .overlay(
                RoundedRectangle(cornerRadius: PRStyle.cardRadius)
                    .strokeBorder(Color.line, lineWidth: PRStyle.hairline)
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("prhub-search-row-\(item.id)")
    }

    private var stateIcon: AppIcon {
        switch item.state {
        case .open: .openPullRequest
        case .merged: .merged
        case .closed: .closed
        }
    }

    private var stateTone: Color {
        switch item.state {
        case .open: .toneGood
        case .merged: .toneMerged
        case .closed: .toneBad
        }
    }
}
