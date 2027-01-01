#if os(iOS)
    import PRKitCore
    import PRKitDesign
    import SwiftUI
    import UIKit

    /// Where pinned content sits over the code: the top inset, the file header under it, and whether the topmost pinned
    /// thing's fill reaches up through the inset (the bars gone). The key lines strip, when there is one, is the topmost:
    /// it is the inset's last `stripHeight` points, right above the header (DESIGN.md, The key lines strip). A strip
    /// pinned under the header starts at `belowHeader`.
    struct DiffPinnedLayout: Equatable {
        let topInset: CGFloat
        let headerHeight: CGFloat
        let reachesTop: Bool
        var stripHeight: CGFloat = 0

        var belowHeader: CGFloat {
            topInset + headerHeight
        }

        /// Where the key lines strip starts: the top the header would have without it.
        var stripTop: CGFloat {
            topInset - stripHeight
        }

        /// How far above the pinned header its fill reaches: none under a strip, which reaches instead.
        var reach: CGFloat {
            reachesTop && stripHeight == 0 ? topInset : 0
        }

        /// How far above the key lines strip its fill reaches.
        var stripReach: CGFloat {
            reachesTop ? stripTop : 0
        }
    }

    extension DiffTableContainer {
        /// Debug builds: `-PRHubNoReservedRegions` takes the path for systems without reserved regions, to check it on a
        /// newer Simulator.
        static let ignoresReservedRegions: Bool = {
            #if DEBUG
                ProcessInfo.processInfo.arguments.contains("-PRHubNoReservedRegions")
            #else
                false
            #endif
        }()
    }

    extension DiffTableContainer {
        /// A line of code, or one piece of a long one where lines wrap: the line's numbers are beside its first.
        func lineCell(_ index: Int, piece: Int = 0, at indexPath: IndexPath) -> UITableViewCell {
            let cell = table.dequeueReusableCell(withIdentifier: DiffLineCell.identifier, for: indexPath)
            let line = document.lines[index]
            if rows.wraps {
                // Before the table has a width a row is asked for by a test alone, and nothing is narrow enough to wrap.
                let wrap = wrap ?? DiffWrap(metrics: metrics, width: DiffWrap.unbounded)
                (cell as? DiffLineCell)?.configure(
                    line: line, wrapped: wrap.text(line: index, piece: piece, of: document), isFirstPiece: piece == 0,
                    rows: rows.cut.contains(index) ? DiffWrap.shownRows : 0, metrics: metrics,
                    digits: document.lineNumberDigits
                )
            } else {
                let text = document.codeText(of: line, limit: DiffDocument.columns)
                (cell as? DiffLineCell)?.configure(
                    line: line, text: document.isClipped(line) ? "\(text)⋯" : text,
                    metrics: metrics, digits: document.lineNumberDigits
                )
            }
            mark(cell, line: index, at: indexPath)
            // The number cell sits beside the line's first piece, where its numbers are.
            (cell as? DiffLineCell)?.setKeyLine(piece == 0 && rows.keyLines.contains(index))
            cell.accessibilityIdentifier = DiffLineNames.identifier(line, index: index, piece: piece)
            return cell
        }

        /// The row that offers a gap, "Show 12 hidden lines", with the hunk header's ground: the lines belong between
        /// two hunks. While its file is read it turns the small spinner; a read that failed says why in its place,
        /// with Try again. `part` is "more" for "Show N more lines" and "less" for "Show less".
        func gapCell(_ gap: DiffRows.Gap, part: String? = nil, at indexPath: IndexPath) -> UITableViewCell {
            if part == nil, case let .failed(words) = gap.state {
                return hostedCell(at: indexPath, id: gap.failureID) {
                    DiffGapFailure(gap: gap, words: words) { [weak self] in self?.actions.hidden.retry(gap) }
                }
            }
            let cell = table.dequeueReusableCell(withIdentifier: DiffRestCell.identifier, for: indexPath)
            let title = part == "more" ? gap.moreTitle : part == "less" ? DiffRows.Gap.lessTitle : gap.title
            (cell as? DiffRestCell)?.configure(
                title: title, metrics: metrics, digits: document.lineNumberDigits,
                isBusy: part == nil && gap.state == .loading
            )
            cell.backgroundColor = DiffStyle.background(.hunk)
            cell.accessibilityIdentifier = gap.identifier(part)
            cell.accessibilityValue = part == nil ? gap.spokenValue : nil
            return cell
        }

        func gapRowHeight(_ gap: DiffRows.Gap) -> CGFloat {
            if case .failed = gap.state {
                return UITableView.automaticDimension
            }
            return max(metrics.rowHeight, DiffMetrics.minimumTapTarget)
        }

        /// "Show full line", under the start of a very long line, on the line's own colour; "Show less" under its end.
        func restCell(_ index: Int, isLess: Bool = false, at indexPath: IndexPath) -> UITableViewCell {
            let cell = table.dequeueReusableCell(withIdentifier: DiffRestCell.identifier, for: indexPath)
            let line = document.lines[index]
            (cell as? DiffRestCell)?.configure(
                title: isLess ? DiffWrap.lessTitle : DiffWrap.restTitle(line), metrics: metrics, digits: document.lineNumberDigits
            )
            cell.backgroundColor = DiffStyle.background(line.kind)
            cell.accessibilityIdentifier = "diff-line-\(index)-\(isLess ? "less" : "rest")"
            cell.accessibilityValue = nil
            return cell
        }

        /// Yellow for the line being commented on. A key line keeps its own ground: its number cell marks it, and the
        /// one being looked at has its note under it.
        func mark(_ cell: UITableViewCell, line index: Int, at _: IndexPath) {
            let isSelected = index == composing
            cell.backgroundColor = isSelected ? DiffStyle.selectedLine : DiffStyle.background(document.lines[index].kind)
            cell.accessibilityValue = DiffLineNames.value(
                isKeyLine: rows.keyLines.contains(index), isSelected: index == rows.noteLine
            )
        }

        /// `id` keeps a reused cell's SwiftUI state from following it: a half-typed reply would show under another thread.
        func hostedCell(
            at indexPath: IndexPath, id: some Hashable, @ViewBuilder content: () -> some View
        ) -> UITableViewCell {
            let cell = table.dequeueReusableCell(withIdentifier: Self.hostedIdentifier, for: indexPath)
            let width = bounds.width - DiffStyle.threadInset * 2
            cell.selectionStyle = .none
            cell.contentConfiguration = UIHostingConfiguration {
                content()
                    .id(id)
                    .environment(\.openURL, actions.openURL)
                    .frame(width: width)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .margins(.all, DiffStyle.threadInset)
            pinToScreen(cell)
            return cell
        }

        func threadCell(_ thread: PullRequestDetail.Thread, at indexPath: IndexPath) -> UITableViewCell {
            let isCollapsed = thread.isResolved != actions.folds.isFlipped(thread.id)
            return hostedCell(at: indexPath, id: thread.id) {
                PRThreadCard(
                    thread: thread, isCollapsed: isCollapsed, replyText: actions.replyText(thread),
                    onToggle: { [weak self] in self?.toggleThread(thread.id) },
                    reply: { [weak self] text in try await self?.actions.reply(thread, text) },
                    setResolved: { [weak self] in try await self?.actions.setResolved(thread, $0) }
                )
            }
        }

        func noteCell(at indexPath: IndexPath) -> UITableViewCell {
            guard let note = rows.note else {
                return UITableViewCell()
            }
            return hostedCell(at: indexPath, id: note.id) {
                PRKeyLineNote(item: note, actions: actions)
                    .keyLineEdge(inset: DiffStyle.threadInset)
            }
        }
    }

    extension DiffTableContainer {
        /// A pending comment's card, whole: the least scroll that shows all of it, its foot above the room kept for the
        /// floating controls (the table's bottom inset). Once the card has its new height: GitHub's reason and its
        /// buttons fold in, and a closed box folds away.
        func reveal(pending id: String) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self, let place = rows.place(ofPending: id), place.file < table.numberOfSections,
                      place.row < table.numberOfRows(inSection: place.file)
                else {
                    return
                }
                table.layoutIfNeeded()
                table.scrollToRow(at: IndexPath(row: place.row, section: place.file), at: .none, animated: true)
            }
        }
    }

    // MARK: - The bars and the keyboard

    extension DiffTableContainer {
        /// The bars leave as the reader goes down the code and come back as they go up (`DiffBars`). Only a finger's scroll
        /// hides them: a jump to a key line shouldn't.
        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard scrollView === table else {
                return
            }
            let scroll = barsScroll(byFinger: table.isTracking || table.isDecelerating)
            if !scroll.byFinger || scroll.offset >= scroll.bottom || abs(scroll.moved) >= DiffBars.dragThreshold {
                lastScrollY = scroll.offset
            }
            apply(DiffBars.decide(scroll))
            reportFileOnTop()
            reachHeaders()
        }

        /// The pinned header, and one the next is pushing out, fill the status bar above them while the bars are gone.
        /// Drawn by the header itself, it sits under the same scroll edge effect as the header (jai/prhub#212).
        func reachHeaders() {
            let pinnedY = table.contentOffset.y + table.contentInset.top
            let reach = pinnedLayout.reach
            for case let header as DiffFileHeader in table.subviews {
                header.setReach(header.frame.minY <= pinnedY + 0.5 ? reach : 0)
            }
        }

        /// The file whose header or lines are just under the bars, and the current scroll anchor for fold transitions.
        private func reportFileOnTop() {
            let top = CGPoint(x: 0, y: table.contentOffset.y + topInset + 1)
            let topPath = table.indexPathForRow(at: top) ?? table.indexPathsForVisibleRows?.first
            if let topPath {
                actions.showsFileOnTop(topPath.section)
                if hasPlacedTop {
                    let offsetY = max(0, table.contentOffset.y + topInset)
                    actions.recordScrollAnchor(
                        DiffScrollAnchor(section: topPath.section, row: topPath.row, offsetY: offsetY)
                    )
                }
            }
        }

        /// The status bar's tap goes to the top, where the bars belong.
        func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
            if scrollView === table {
                setBarsHidden(false)
            }
            return scrollView === table
        }

        /// After the list changed under the bars without a finger: a fold, a new size, the bars' own inset. Once the layout
        /// has settled, and once however often it asks.
        func settleBars() {
            guard !isSettlingBars else {
                return
            }
            isSettlingBars = true
            DispatchQueue.main.async { [weak self] in
                guard let self else {
                    return
                }
                isSettlingBars = false
                if DiffBars.decide(barsScroll(byFinger: false)) == .show {
                    actions.setBarsHidden(false)
                }
            }
        }

        func barsScroll(byFinger: Bool) -> DiffBars.Scroll {
            DiffBars.Scroll(
                offset: table.contentOffset.y, moved: table.contentOffset.y - lastScrollY,
                contentHeight: table.contentSize.height, visibleHeight: table.bounds.height,
                topInset: table.contentInset.top, bottomInset: table.contentInset.bottom, byFinger: byFinger,
                isKeyboardUp: isKeyboardUp
            )
        }

        private func apply(_ decision: DiffBars.Decision) {
            switch decision {
            case .show: setBarsHidden(false)
            case .hide: setBarsHidden(true)
            case .keep: break
            }
        }

        func update(proposedTopInset next: CGFloat, headerReachesTop reaches: Bool) {
            proposedTopInset = next
            headerReachesTop = reaches
            applyTopInset()
        }

        /// The window's safe area moved: a turn, the status bar, a scene resized.
        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            applyTopInset()
        }

        /// With the bars gone only the status bar is above the diff, and the window knows how tall it is, read now. SwiftUI's
        /// safe area can still hold the room of a hidden bar: a right-handed iPad's split view keeps the tab pill's
        /// (jai/prhub#212). An iPad window's controls sit in neither, over the pinned header's path: it goes below them, and
        /// its reach fills up to the window's top edge behind them.
        func applyTopInset() {
            let windowTop = window?.safeAreaInsets.top ?? proposedTopInset
            let top = headerReachesTop ? max(min(proposedTopInset, windowTop), windowControlsBottom()) : proposedTopInset
            update(topInset: top + pinnedStrip.height)
            reachHeaders()
            placeStrip()
        }

        /// Where pinned content sits over the code, for anything pinned with the file header (`DiffPinnedLayout`).
        var pinnedLayout: DiffPinnedLayout {
            DiffPinnedLayout(
                topInset: topInset, headerHeight: metrics.fileHeaderHeight, reachesTop: headerReachesTop, stripHeight: pinnedStrip.height
            )
        }

        /// How far down, from the diff's top, a window's controls cover a header pinned under the safe area; 0 with none.
        private func windowControlsBottom() -> CGFloat {
            guard let window else {
                return 0
            }
            let band = CGRect(
                x: bounds.minX, y: bounds.minY, width: bounds.width, height: window.safeAreaInsets.top + metrics.fileHeaderHeight
            )
            if #available(iOS 27.1, *), !Self.ignoresReservedRegions {
                let covering = reservedRegions(kind: .occlusion).filter { $0.frame.intersects(band) }
                return covering.map { $0.frame.maxY - bounds.minY }.max() ?? 0
            }
            // Before iOS 27.1 nothing reports the controls themselves: a window smaller than its screen has them in its top
            // leading corner, which the diff holds when it starts there, and its safe area adapted to that corner clears them.
            let origin = convert(bounds.origin, to: window)
            guard let screen = window.windowScene?.screen, window.bounds.size != screen.bounds.size,
                  origin.y < 1, origin.x < 1
            else {
                return 0
            }
            return window.edgeInsets(for: .safeArea(cornerAdaptation: .vertical)).top
        }

        /// Soon, not now: a scroll or a fold can come while SwiftUI is updating the table, and the screen holds the bars.
        func setBarsHidden(_ isHidden: Bool) {
            DispatchQueue.main.async { [actions] in actions.setBarsHidden(isHidden) }
        }

        /// A tap below the last row, where there's no code to tap, brings the bars back.
        @objc func tappedBelowRows(_ tap: UITapGestureRecognizer) {
            if tap.location(in: table).y > table.contentSize.height {
                setBarsHidden(false)
            }
        }

        func watchKeyboard() {
            let center = NotificationCenter.default
            let observe: (Notification.Name, Bool) -> NSObjectProtocol = { [weak self] name, isUp in
                center.addObserver(forName: name, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated {
                        self?.isKeyboardUp = isUp
                        self?.actions.setKeyboardUp(isUp)
                    }
                }
            }
            keyboardObservers = [
                observe(UIResponder.keyboardWillShowNotification, true),
                observe(UIResponder.keyboardWillHideNotification, false),
            ]
        }
    }

    /// UIKit stops the back swipe while the nav bar is hidden, and the bars leave while the diff is read; the diff's sideways
    /// scroll would take the swipe from the screen's edge besides. This keeps it, for as long as the diff is on screen,
    /// whenever there's a screen to go back to: the swipe begins with the bars gone, and the diff's scrolls wait for it.
    final class BackSwipeKeeper: NSObject, UIGestureRecognizerDelegate {
        private weak var navigation: UINavigationController?
        private weak var previous: UIGestureRecognizerDelegate?
        private var previousContentPopEnabled: Bool?
        /// The diff's scroll views, which give way to the swipe.
        private var scrollViews: [Weak] = []

        private struct Weak {
            weak var view: UIScrollView?
        }

        func keep(on next: UINavigationController?, over views: [UIScrollView]) {
            scrollViews = views.map(Weak.init)
            guard next !== navigation else {
                return
            }
            navigation?.interactivePopGestureRecognizer?.delegate = previous
            if let previousContentPopEnabled {
                navigation?.interactiveContentPopGestureRecognizer?.isEnabled = previousContentPopEnabled
            }
            navigation = next
            previous = next?.interactivePopGestureRecognizer?.delegate
            next?.interactivePopGestureRecognizer?.delegate = self
            previousContentPopEnabled = next?.interactiveContentPopGestureRecognizer?.isEnabled
            // A rightward code pan at its left edge stays in the diff. Back still starts at the screen's edge.
            next?.interactiveContentPopGestureRecognizer?.isEnabled = false
        }

        func gestureRecognizerShouldBegin(_: UIGestureRecognizer) -> Bool {
            (navigation?.viewControllers.count ?? 0) > 1
        }

        func gestureRecognizer(
            _: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer
        ) -> Bool {
            scrollViews.contains { $0.view?.panGestureRecognizer === other }
        }
    }

    /// Wrapped, the code has nowhere to go sideways, so neither scroll view takes a sideways drag, and the table took the
    /// lifted finger for a tap on the line under it: the comment box opened (CI's recording, 2026-11-25). This takes
    /// the drag and does nothing with it, so the touch is cancelled as a scroll's would be.
    @MainActor
    final class SidewaysDragSink: NSObject, UIGestureRecognizerDelegate {
        let pan = UIPanGestureRecognizer()
        private let wraps: () -> Bool

        init(wraps: @escaping () -> Bool) {
            self.wraps = wraps
            super.init()
            pan.delegate = self
        }

        func gestureRecognizerShouldBegin(_: UIGestureRecognizer) -> Bool {
            let speed = pan.velocity(in: pan.view)
            return wraps() && abs(speed.x) > abs(speed.y)
        }

        /// Beside the others, the back swipe from the screen's edge among them: it only cancels the touch.
        func gestureRecognizer(
            _: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
#endif
