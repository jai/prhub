import PRKitCore
import PRKitDesign
import SwiftUI

/// What the diff page asks of its session: stepping through key lines, what it says about itself, and viewed marks.
extension PRSession {
    var descriptionScrollOffsetY: CGFloat {
        get { scrollState.descriptionOffsetY }
        set { scrollState.descriptionOffsetY = newValue }
    }

    var diffScrollAnchor: DiffScrollAnchor? {
        get { scrollState.diffAnchor }
        set { scrollState.diffAnchor = newValue }
    }

    /// Another context's list may not hold the key line being looked at: it closes. A new list redraws each key line's
    /// number cell in the diff (DESIGN.md, A key line).
    func keyLinesChanged(from old: PRKeyLinesState) {
        if case let .ready(lines) = keyLines, let selected = selectedKeyLine,
           !lines.items.contains(where: { $0.id == selected.id })
        {
            closeKeyLine()
        } else if old.itemIDs != keyLines.itemIDs {
            rebuildRows()
        }
    }

    /// Key lines ordered deterministically top-to-bottom to match the diff's file order and line numbers. Both the Key
    /// lines sidebar list and the bottom prev/next stepper read from this single ordered list.
    var keyLineItems: [PRKeyLines.Item] {
        guard offersKeyLines, case let .ready(lines) = keyLines else {
            return []
        }
        let files: [String]
        if case let .document(document, _) = content?.diff {
            files = document.files
        } else {
            files = []
        }
        return PRKeyLines.ordered(lines.items, files: files)
    }

    /// The Worker's AI features, as `GET /device/config` has them in PRHub; all three in Jai's build.
    var offersKeyLines: Bool {
        model.configuration.isOn(.keyLines)
    }

    /// The PR at a glance from the answer on the phone, read by its diff, or observed from an existing Worker job.
    var summary: PRKeyLines.Summary? {
        guard offersKeyLines || keyLinesHint != nil else {
            return nil
        }
        if case let .ready(lines) = keyLines, let summary = lines.summary {
            return summary
        }
        return backgroundReviewLines?.summary ?? heldKeyLines?.summary
    }

    /// Why key lines are off and how to turn them on, while they are (`PRKitConfiguration.keyLinesHint`).
    var keyLinesHint: PREmptyHint? {
        offersKeyLines ? nil : model.configuration.keyLinesHint
    }

    /// Whether the panel has a Key lines page: the Worker has key lines, or the host has a way to turn them on.
    var showsKeyLinesPage: Bool {
        offersKeyLines || keyLinesHint != nil
    }

    /// The panel's page as it opens: the one last picked, or Files alone when there is no Key lines page.
    var shownNavigatorPage: PRNavigatorPage {
        showsKeyLinesPage ? navigatorPage : .files
    }

    /// A PR never read on this device, opened with no network: its screen says it comes once the network does, not
    /// that the read failed.
    var isNotSavedOffline: Bool {
        if case .failed = state, !model.network.isOnline {
            return true
        }
        return false
    }

    var offersAsk: Bool {
        model.configuration.isOn(.askAI)
    }

    var askSetupProblem: String? {
        offersAsk ? nil : model.configuration.askSetupProblem
    }

    /// Your standing review, which the review bar shows as chosen.
    var yourReview: PRJaiReview? {
        if let review = model.yourReview(on: ref) {
            return review
        }
        // A merged PR or a link can open with no row in the open list. Its detail still has the review.
        guard let login = model.configuration.login, let detail = content?.detail else {
            return nil
        }
        let decision = detail.reviews.nodes.last { review in
            review.author?.login.caseInsensitiveCompare(login) == .orderedSame &&
                review.submittedAt != nil &&
                (review.state == "APPROVED" || review.state == "CHANGES_REQUESTED" || review.state == "DISMISSED")
        }
        return decision.flatMap { PRJaiReview(rawValue: $0.state.lowercased()) }
    }

    var offersRewrite: Bool {
        model.configuration.isOn(.rewrite)
    }

    /// Previous or next key line not yet checked off, going round; every one once all are. With none selected, next
    /// is the first and previous the last.
    func stepKeyLine(by step: Int) {
        let items = keyLineItems
        let open = items.filter { !isReviewed($0) }
        let stops = open.isEmpty ? items : open
        guard !stops.isEmpty else {
            return
        }
        guard let current = items.firstIndex(where: { $0.id == selectedKeyLine?.id }) else {
            show(step > 0 ? stops[0] : stops[stops.count - 1])
            return
        }
        // From the one on show, which may itself be checked off, to the next stop in the list's order.
        for offset in 1 ... items.count {
            let item = items[((current + step * offset) % items.count + items.count) % items.count]
            if stops.contains(where: { $0.id == item.id }) {
                show(item)
                return
            }
        }
    }

    /// How the diff got here, for the panel's foot and the log.
    func summary(_ document: DiffDocument) -> String {
        let scrollable = timer.milliseconds.map { "\(Int($0.rounded())) ms to scrollable" } ?? "…"
        let size = document.data.count.formatted(.byteCount(style: .file))
        return "\(scrollable) · \(document.diffLineCount) lines · \(size) · \(isPreloaded ? "preloaded" : "live")"
    }

    func setViewed(_ isViewed: Bool, path: String) {
        guard let id = content?.detail.id else {
            return
        }
        let wasViewed = viewedFiles.contains(path)
        if isViewed {
            viewedFiles.insert(path)
        } else {
            viewedFiles.remove(path)
        }
        notice = nil
        // Jai's `-UXFixtures` samples: nothing is marked anywhere but here.
        if model.samples?.answersOnPhone == false {
            return
        }
        Task {
            do {
                // Posted or saved to go: the file stays marked either way.
                _ = try await model.write(.viewed(pullRequest: id, path: path, viewed: isViewed), to: ref)
            } catch {
                if wasViewed {
                    viewedFiles.insert(path)
                } else {
                    viewedFiles.remove(path)
                }
                notice = .failed(error.localizedDescription)
            }
        }
    }
}

/// Where the diff's panel of files and key lines goes: over the diff, which dims under it, or beside it as a column when
/// the screen is wide enough for both.
enum PRPanelPlacement: Equatable {
    case overlay, column

    /// A regular width with room for the column and a diff of `PanelStyle.diffWidth`. On macOS (`prefersColumn`), the
    /// panel is always a non-blocking column beside the diff so the diff stays scrollable and interactive.
    static func fitting(width: CGFloat, isRegularWidth: Bool, prefersColumn: Bool = false) -> PRPanelPlacement {
        if prefersColumn {
            return .column
        }
        return isRegularWidth && width >= PanelStyle.columnWidth + PanelStyle.diffWidth ? .column : .overlay
    }

    /// How wide the trailing column sits beside the diff: `PanelStyle.columnWidth` when there is room, scaling down to
    /// `PanelStyle.macMinColumnWidth` in narrower Mac windows so both the diff and the panel stay readable.
    static func columnWidth(in totalWidth: CGFloat) -> CGFloat {
        guard totalWidth > 0 else {
            return PanelStyle.columnWidth
        }
        let fitted = (totalWidth * PanelStyle.maxColumnFraction).rounded(.down)
        return min(PanelStyle.columnWidth, max(PanelStyle.macMinColumnWidth, fitted))
    }
}

/// The diff's screen: its arrival, its panel, and stepping file to file from the keyboard.
extension PRSession {
    /// The diff came on screen. Its timer counts from here when the reader came from the description; a diff opened
    /// straight from a row or link counts from that tap.
    func diffAppeared() {
        isDiffOnScreen = true
        barsHidden = false
        if !hasShownDiff {
            hasShownDiff = true
            if hasShownDescription {
                timer.restart()
            }
        }
        if opensPanelOnArrival {
            opensPanelOnArrival = false
            // A line's half-written comment stays in view; the panel waits for its button.
            if composingLine == nil {
                openPanel(on: .keyLines)
            }
        }
    }

    func diffDisappeared() {
        isDiffOnScreen = false
        barsHidden = false
    }

    var isPanelOpen: Bool {
        switch panelPlacement {
        case .overlay: isShowingNavigator
        case .column: !isPanelColumnHidden
        }
    }

    func openPanel(on page: PRNavigatorPage? = nil) {
        withAnimation(AppMotion.fold) {
            if let page {
                navigatorPage = page
            }
            switch panelPlacement {
            case .overlay: isShowingNavigator = true
            case .column: isPanelColumnHidden = false
            }
        }
    }

    func closePanel() {
        guard isPanelOpen else {
            return
        }
        withAnimation(AppMotion.fold) {
            switch panelPlacement {
            case .overlay: isShowingNavigator = false
            case .column: isPanelColumnHidden = true
            }
        }
    }

    /// The panel button and its shortcut: open it, or put it away.
    func togglePanel() {
        if isPanelOpen {
            closePanel()
        } else {
            openPanel()
        }
    }

    /// The width changed. Wider, the column shows; narrower, the panel waits for its button rather than cover the code.
    func placePanel(_ placement: PRPanelPlacement) {
        guard placement != panelPlacement else {
            return
        }
        panelPlacement = placement
        isShowingNavigator = false
        if placement == .column {
            isPanelColumnHidden = false
        }
    }

    /// The next or previous file from the one at the top of the screen, going round.
    func stepFile(by step: Int, in files: [DiffRows.File]) {
        guard !files.isEmpty else {
            return
        }
        let next = topFile.map { ($0 + step + files.count) % files.count } ?? (step > 0 ? 0 : files.count - 1)
        topFile = next
        show(file: files[next].path)
    }

    /// Viewed on or off for the file at the top of the screen.
    func toggleViewedOnTopFile(in files: [DiffRows.File]) {
        guard let index = topFile ?? files.indices.first, files.indices.contains(index) else {
            return
        }
        let path = files[index].path
        setViewed(!viewedFiles.contains(path), path: path)
    }
}

/// A hardware keyboard's way round the diff on show (an iPad's, a Mac's): the next and previous file, Viewed on the file
/// at the top, and the panel. Each is a button, so the system lists it under ⌘. It sits on the PRs tab, above both of a
/// wide screen's columns, so it answers wherever the focus is.
struct PRDiffShortcuts: View {
    let session: PRSession

    var body: some View {
        let files = session.content.flatMap { content -> [DiffRows.File]? in
            guard case let .document(_, rows) = content.diff else {
                return nil
            }
            return rows.files
        } ?? []
        Group {
            Button("Next file") { session.stepFile(by: 1, in: files) }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            Button("Previous file") { session.stepFile(by: -1, in: files) }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            Button("Toggle viewed") { session.toggleViewedOnTopFile(in: files) }
                .keyboardShortcut("v", modifiers: [.command, .control])
            Button(session.isPanelOpen ? "Close panel" : "Open panel") { session.togglePanel() }
                .keyboardShortcut("0", modifiers: [.command, .option])
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }
}
