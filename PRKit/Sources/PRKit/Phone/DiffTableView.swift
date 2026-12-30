#if os(iOS)
    import PRKitCore
    import PRKitDesign
    import SwiftUI
    import UIKit

    /// One tall list, a section per file. Long lines wrap in its width (`DiffRows.wraps`): a line that fits is a row of
    /// the fixed height and is never measured; one that wraps is measured when it comes on screen, and a very long one
    /// is several rows, a piece each. With wrapping off the list sits inside one sideways scroller, every row the
    /// fixed height. Threads and the comment box size themselves, as wide as the screen and not the table, so they
    /// read without scrolling sideways. A tap on a code line highlights it and opens the box under it.
    final class DiffTableContainer: UIScrollView, UITableViewDataSource, UITableViewDelegate {
        static let hostedIdentifier = "hosted"
        /// Past this many rows, a file folds with a cross-dissolve: animating each row out would drop frames.
        private static let animatedFoldLimit = 1500

        let table = DiffTextTable()
        /// Taken with each new `rows`: a sync brings a new diff, and rows of it index lines this one may not have.
        private(set) var document: DiffDocument
        var rows: DiffRows
        private var viewed: Set<String>
        private(set) var metrics: DiffMetrics
        private var lastJump: DiffJump?
        let actions: DiffActions
        /// The line of the document being commented on.
        var composing: Int?
        private var keyboardObserver: NSObjectProtocol?
        var keyboardObservers: [NSObjectProtocol] = []
        var topInset: CGFloat = 0
        var lastScrollY: CGFloat = 0
        var isKeyboardUp = false
        var isSettlingBars = false
        var hasPlacedTop = false
        /// Wrapped rows' heights, by line and piece, at `wrapWidth`: measured once each.
        private var wrapHeights: [WrapKey: CGFloat] = [:]
        private var wrapWidth: CGFloat = 0
        /// Measures a wrapped row as its cell's label will draw it.
        private let wrapSizer = DiffLineCell.wrappingLabel()

        private struct WrapKey: Hashable {
            let line: Int
            let piece: Int
        }

        private let backSwipe = BackSwipeKeeper()
        private(set) lazy var sidewaysDrag = SidewaysDragSink { [weak self] in self?.rows.wraps ?? false }

        init(
            document: DiffDocument, rows: DiffRows, viewed: Set<String>, font: DiffFont,
            onContent: @escaping () -> Void, actions: DiffActions
        ) {
            self.document = document
            self.rows = rows
            self.viewed = viewed
            self.actions = actions
            metrics = DiffMetrics(font, traits: UITraitCollection.current)
            super.init(frame: .zero)
            isDirectionalLockEnabled = true
            alwaysBounceVertical = false
            // The code stops at its edges: a bounce would pull it off the screen's edge, with the header cut where the
            // table ends and the threads pushed off the other side. The table still bounces up and down.
            bounces = false
            showsHorizontalScrollIndicator = false
            // The status bar's tap scrolls one view to the top, and only when one alone asks: the table.
            scrollsToTop = false
            table.onContent = onContent
            table.onContentSize = { [weak self] in self?.settleBars() }
            table.dataSource = self
            table.delegate = self
            table.installSelection(in: self)
            applyMetricsToTable()
            table.sectionHeaderTopPadding = 0
            table.separatorStyle = .none
            table.isDirectionalLockEnabled = true
            table.keyboardDismissMode = .interactive
            table.register(DiffLineCell.self, forCellReuseIdentifier: DiffLineCell.identifier)
            table.register(DiffRestCell.self, forCellReuseIdentifier: DiffRestCell.identifier)
            table.register(DiffHostedCell.self, forCellReuseIdentifier: Self.hostedIdentifier)
            table.register(DiffFileHeader.self, forHeaderFooterViewReuseIdentifier: DiffFileHeader.identifier)
            // Set by hand, from `update(topInset:)`: the bars leaving must not move the code.
            contentInsetAdjustmentBehavior = .never
            table.contentInsetAdjustmentBehavior = .never
            // Room to read the last line above the floating controls.
            table.contentInset.bottom = DiffStyle.controlsClearance
            let belowRows = UITapGestureRecognizer(target: self, action: #selector(tappedBelowRows))
            belowRows.cancelsTouchesInView = false
            table.addGestureRecognizer(belowRows)
            addSubview(table)
            addGestureRecognizer(sidewaysDrag.pan)
            watchKeyboard()
            registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: Self, _) in
                self.remeasure(font: self.metrics.font, lineNumbers: self.metrics.lineNumbers)
            }
        }

        isolated deinit {
            for observer in keyboardObservers {
                NotificationCenter.default.removeObserver(observer)
            }
            if let keyboardObserver {
                NotificationCenter.default.removeObserver(keyboardObserver)
            }
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("not used from a storyboard")
        }

        /// The enclosing view can take hardware keys without bringing up an onscreen keyboard.
        override var canBecomeFirstResponder: Bool {
            table.selectedTextRange != nil
        }

        override var keyCommands: [UIKeyCommand]? {
            NSLog("KEY197 commands first=%d selection=%d", isFirstResponder ? 1 : 0, table.selectedTextRange == nil ? 0 : 1)
            return table.selectionCommands
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            for press in presses {
                if let key = press.key {
                    NSLog("KEY197 down %@ flags=%lu first=%d", key.charactersIgnoringModifiers, key.modifierFlags.rawValue, isFirstResponder ? 1 : 0)
                }
            }
            super.pressesBegan(presses, with: event)
        }

        @objc func extendSelection(_ command: UIKeyCommand) {
            table.extend(command)
        }

        override func copy(_ sender: Any?) {
            table.copy(sender)
        }

        override func selectAll(_ sender: Any?) {
            table.selectAll(sender)
        }

        /// After a post or a sync: the new threads, or the new diff, fade in, with the scroll position kept.
        func update(document: DiffDocument, rows: DiffRows) {
            guard rows.stamp != self.rows.stamp else {
                return
            }
            let rewraps = rows.wraps != self.rows.wraps
            // A comment update can replace the row model without changing any selectable text or row positions.
            let changed = table.hasCodeIndex && (rewraps || self.document.data != document.data
                || self.document.texts.mapValues(\.data) != document.texts.mapValues(\.data)
                || self.rows.files.map(\.rows) != rows.files.map(\.rows))
            table.resetSelection(rowsChanged: changed)
            self.document = document
            self.rows = rows
            wrapHeights.removeAll()
            if rewraps {
                // Wrapped, there is nothing to the side: back to the left edge, and the table to the screen's width.
                contentOffset.x = 0
                setNeedsLayout()
            }
            if let composing, path(ofLine: composing) == nil {
                // The new diff may be shorter: the box's line is gone, so nothing may look it up before it closes.
                if !document.lines.indices.contains(composing) {
                    self.composing = nil
                }
                closeComposer()
            }
            UIView.transition(with: table, duration: 0.25, options: .transitionCrossDissolve) {
                self.table.reloadData()
            }
        }

        /// The space the clock and any bars take. It moves the sticky header and leaves the code where it is, unless the
        /// list is at its very top.
        func update(topInset next: CGFloat) {
            guard next != topInset else {
                return
            }
            let isAtTop = table.contentOffset.y <= -topInset + 1
            topInset = next
            UIView.performWithoutAnimation {
                table.contentInset.top = next
                table.verticalScrollIndicatorInsets.top = next
                if isAtTop {
                    table.contentOffset.y = -next
                }
                table.layoutIfNeeded()
            }
            settleBars()
        }

        /// A file marked viewed folds, and one unmarked opens, wherever the change came from.
        func update(viewed next: Set<String>) {
            for path in next.symmetricDifference(viewed) {
                guard let section = rows.files.firstIndex(where: { $0.path == path }) else {
                    viewed.formSymmetricDifference([path])
                    continue
                }
                let isNowViewed = next.contains(path)
                guard !(composingSection == section && composerHasText) else {
                    viewed.formSymmetricDifference([path])
                    continue
                }
                if composingSection == section {
                    closeComposer()
                }
                refold(section) {
                    viewed.formSymmetricDifference([path])
                    if isCollapsed(section) != isNowViewed {
                        actions.folds.toggle(rows.files[section].foldID)
                    }
                }
                (table.headerView(forSection: section) as? DiffFileHeader)?.setViewed(isNowViewed)
            }
        }

        func update(jump: DiffJump?) {
            guard let jump, jump != lastJump else {
                return
            }
            lastJump = jump
            if let pending = jump.pending {
                reveal(pending: pending)
                return
            }
            guard let section = rows.files.firstIndex(where: { $0.path == jump.path }) else {
                return
            }
            setContentOffset(CGPoint(x: 0, y: contentOffset.y), animated: false)
            let row = rowToShow(jump, in: section)
            highlightLines()
            if let row {
                // A key line's note is the row under its line, and the middle goes to the note: the line sits just above
                // it, and the whole note above the floating controls. With the line in the middle, a tall note (the
                // largest text) ran down to the stepper.
                let under = rows.files[section].rows
                // Past the line's own later pieces, where it is a long one.
                let next = under[(row + 1)...].firstIndex { !$0.continuesLine } ?? under.count
                let shown = next < under.count && under[next] == .note ? next : row
                if table.safeScroll(to: IndexPath(row: shown, section: section), at: .middle, animated: true) {
                    return
                }
            }
            // No such line on screen: the file's top, or its header when it is folded.
            if !table.safeScroll(to: IndexPath(row: 0, section: section), at: .top, animated: true) {
                let end = table.contentSize.height - table.bounds.height
                let top = min(table.rectForHeader(inSection: section).minY, max(end, 0))
                table.setContentOffset(CGPoint(x: 0, y: top), animated: true)
            }
        }

        /// The row of the line asked for, as drawn. Its file opens if it was folded. Nil if the line isn't showing.
        private func rowToShow(_ jump: DiffJump, in section: Int) -> Int? {
            guard let target = jump.line, let side = jump.side,
                  let index = document.lines.firstIndex(where: {
                      $0.file == section && (side == .right ? $0.newLine : $0.oldLine) == target
                  }),
                  let row = path(ofLine: index)?.row
            else {
                return nil
            }
            if isCollapsed(section) {
                toggleFile(section)
            }
            return row
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            var responder = next
            while let current = responder, !(current is UIViewController) {
                responder = current.next
            }
            backSwipe.keep(
                on: window == nil ? nil : (responder as? UIViewController)?.navigationController, over: [self, table]
            )
            // Back on screen, as the reader left it or not: the bars are there to leave by.
            if window != nil {
                setBarsHidden(false)
            }
        }

        /// Runs on every sideways scroll too, which is what keeps the file headers on screen.
        override func layoutSubviews() {
            super.layoutSubviews()
            let codeWidth = CGFloat(DiffDocument.columns + 2) * metrics.columnWidth
            let width = rows.wraps
                ? bounds.width : max(bounds.width, codeWidth + metrics.codeX(digits: document.lineNumberDigits))
            // Without animation: the tab bar leaving grows this view inside the bars' animation, and an animated frame
            // animates the table's bounds, its scroll position included. The rows then freeze under the finger.
            UIView.performWithoutAnimation {
                table.frame = CGRect(x: 0, y: 0, width: width, height: bounds.height)
                rewrap(to: width)
                table.layoutIfNeeded()
            }
            // A table with no size yet can't hold an offset, so the first one waits for this.
            if !hasPlacedTop, bounds.height > 0 {
                hasPlacedTop = true
                if let saved = actions.initialScrollAnchor(), saved.offsetY > 1 {
                    if saved.section < table.numberOfSections,
                       saved.row < table.numberOfRows(inSection: saved.section)
                    {
                        table.scrollToRow(
                            at: IndexPath(row: saved.row, section: saved.section),
                            at: .top,
                            animated: false
                        )
                    } else {
                        table.contentOffset.y = min(max(-topInset, saved.offsetY - topInset), maxOffsetY)
                    }
                } else {
                    table.contentOffset.y = -topInset
                }
                lastScrollY = table.contentOffset.y
            }
            contentSize = CGSize(width: width, height: bounds.height)
            for case let header as DiffFileHeader in table.subviews {
                header.pin(toVisibleWidth: bounds.width, offsetX: contentOffset.x)
            }
            for cell in table.visibleCells where cell.reuseIdentifier == Self.hostedIdentifier {
                pinToScreen(cell)
            }
        }

        /// A new width, the first or a turned screen's: wrapped lines break elsewhere, so every row's height is asked for
        /// again, and the row that was at the top stays there.
        private func rewrap(to width: CGFloat) {
            guard rows.wraps, width != wrapWidth else {
                return
            }
            let top = wrapWidth > 0 ? table.indexPathsForVisibleRows?.first : nil
            wrapWidth = width
            wrapHeights.removeAll()
            table.reloadData()
            if let top, top.section < table.numberOfSections, top.row < table.numberOfRows(inSection: top.section) {
                table.layoutIfNeeded()
                table.scrollToRow(at: top, at: .top, animated: false)
            }
        }

        /// The code's room when lines wrap; nil when they scroll, or before the table has a width.
        var wrap: DiffWrap? {
            guard rows.wraps, wrapWidth > 0 else {
                return nil
            }
            return DiffWrap(
                metrics: metrics, width: metrics.codeWidth(inRow: wrapWidth, digits: document.lineNumberDigits)
            )
        }

        /// A code row's height: the fixed one unless the piece wraps, and then what its label measures, kept.
        private func codeRowHeight(line: Int, piece: Int) -> CGFloat {
            guard let wrap else {
                return metrics.rowHeight
            }
            if wrap.isOneRow(line: line, piece: piece, of: document) {
                return metrics.rowHeight
            }
            let key = WrapKey(line: line, piece: piece)
            if let height = wrapHeights[key] {
                return height
            }
            let text = wrap.text(line: line, piece: piece, of: document)
            wrapSizer.attributedText = text
            wrapSizer.lineBreakMode = DiffWrap.lineBreakMode(of: text)
            let size = wrapSizer.sizeThatFits(CGSize(width: wrap.width, height: .greatestFiniteMagnitude))
            let height = wrap.height(wrap.height(fitting: size.height), isCut: rows.cut.contains(line))
            wrapHeights[key] = height
            return height
        }

        /// A thread or a key line's note is the screen's width: it stays on screen while the code scrolls sideways, as the
        /// file headers do.
        func pinToScreen(_ cell: UITableViewCell) {
            (cell as? DiffHostedCell)?.offsetX = contentOffset.x
        }

        private var composingSection: Int? {
            composing.map { document.lines[$0].file }
        }

        private var composerHasText: Bool {
            composing.map { !actions.text(document.lines[$0]).wrappedValue.allSatisfy(\.isWhitespace) } ?? false
        }

        private func path(ofLine index: Int) -> IndexPath? {
            guard document.lines.indices.contains(index), rows.files.indices.contains(document.lines[index].file) else {
                return nil
            }
            let section = document.lines[index].file
            return rows.files[section].rows.firstIndex(of: .line(index)).map { IndexPath(row: $0, section: section) }
        }

        /// A viewed file starts folded, as on GitHub, and a tap on its header still opens it.
        private func isCollapsed(_ section: Int) -> Bool {
            let file = rows.files[section]
            return viewed.contains(file.path) != actions.folds.isFlipped(file.foldID)
        }

        func row(at indexPath: IndexPath) -> DiffRows.Row {
            rows.files[indexPath.section].rows[indexPath.row]
        }

        func numberOfSections(in _: UITableView) -> Int {
            rows.files.count
        }

        func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
            guard !isCollapsed(section) else {
                return 0
            }
            return rows.files[section].rows.count
        }

        func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
            let header = tableView.dequeueReusableHeaderFooterView(withIdentifier: DiffFileHeader.identifier)
            guard let header = header as? DiffFileHeader else {
                return nil
            }
            let file = rows.files[section]
            let isViewed = viewed.contains(file.path)
            header.configure(
                file, section: section, isCollapsed: isCollapsed(section), isViewed: isViewed, metrics: metrics
            )
            header.onTap = { [weak self] in self?.toggleFile(section) }
            header.onViewed = { [weak self] in self?.actions.setViewed($0, file.path) }
            header.onWhole = { [weak self] in self?.actions.hidden.setWholeFile($0, file.path) }
            header.pin(toVisibleWidth: bounds.width, offsetX: contentOffset.x)
            return header
        }

        func tableView(_: UITableView, heightForHeaderInSection _: Int) -> CGFloat {
            metrics.fileHeaderHeight
        }

        func tableView(_: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
            switch row(at: indexPath) {
            case let .line(index): codeRowHeight(line: index, piece: 0)
            case let .piece(index, piece): codeRowHeight(line: index, piece: piece)
            case .rest, .less, .gapMore, .gapLess: max(metrics.rowHeight, DiffMetrics.minimumTapTarget)
            case let .gap(index): gapRowHeight(rows.gaps[index])
            case .thread, .draft, .note: UITableView.automaticDimension
            }
        }

        /// The table's guess for a row not yet on screen: a wrapped piece's from its length, so the scroll bar and a
        /// jump to a far line are about right before anything is measured.
        func tableView(_: UITableView, estimatedHeightForRowAt indexPath: IndexPath) -> CGFloat {
            guard let wrap else {
                return metrics.rowHeight
            }
            switch row(at: indexPath) {
            case let .line(index):
                let rows = wrap.estimatedRows(line: index, piece: 0, of: document)
                return wrap.height(wrap.height(rows: rows), isCut: self.rows.cut.contains(index))
            case let .piece(index, piece):
                return wrap.height(rows: wrap.estimatedRows(line: index, piece: piece, of: document))
            case .rest, .less, .thread, .draft, .note, .gap, .gapMore, .gapLess:
                return metrics.rowHeight
            }
        }

        func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
            switch row(at: indexPath) {
            case let .line(index):
                return lineCell(index, at: indexPath)
            case let .piece(index, piece):
                return lineCell(index, piece: piece, at: indexPath)
            case let .rest(index):
                return restCell(index, at: indexPath)
            case let .less(index):
                return restCell(index, isLess: true, at: indexPath)
            case let .thread(index):
                return threadCell(rows.threads[index], at: indexPath)
            case let .draft(index):
                let comment = rows.pending[index]
                return hostedCell(at: indexPath, id: comment.id) {
                    PRPendingCard(comment: comment, actions: actions.pending)
                }
            case .note:
                return noteCell(at: indexPath)
            case let .gap(index):
                return gapCell(rows.gaps[index], at: indexPath)
            case let .gapMore(index):
                return gapCell(rows.gaps[index], part: "more", at: indexPath)
            case let .gapLess(index):
                return gapCell(rows.gaps[index], part: "less", at: indexPath)
            }
        }
    }

    // MARK: - Display metrics and comment box

    extension DiffTableContainer {
        /// A new font or line-number gutter mode: the code and headers redraw, crossfading, where the reader was.
        func update(font: DiffFont, lineNumbers: DiffLineNumbers? = nil) {
            let nextLineNumbers = lineNumbers ?? metrics.lineNumbers
            guard font != metrics.font || nextLineNumbers != metrics.lineNumbers else {
                return
            }
            remeasure(font: font, lineNumbers: nextLineNumbers)
        }

        func remeasure(font: DiffFont, lineNumbers: DiffLineNumbers) {
            metrics = DiffMetrics(font, traits: traitCollection, lineNumbers: lineNumbers)
            wrapHeights.removeAll()
            applyMetricsToTable()
            setNeedsLayout()
            if window != nil {
                UIView.transition(with: table, duration: 0.25, options: .transitionCrossDissolve) {
                    self.table.reloadData()
                }
            } else {
                table.reloadData()
            }
        }

        func applyMetricsToTable() {
            table.estimatedRowHeight = metrics.rowHeight
            table.estimatedSectionHeaderHeight = metrics.fileHeaderHeight
            table.sectionHeaderHeight = metrics.fileHeaderHeight
        }

        /// A single pointer click reaches didSelectRowAt through the click recognizer after UIKit rules out a double click.
        func tableView(_: UITableView, willSelectRowAt indexPath: IndexPath) -> IndexPath? {
            table.handlesPointerClick ? nil : indexPath
        }

        func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
            tableView.deselectRow(at: indexPath, animated: false)
            if table.selectedTextRange?.isEmpty == false {
                table.resetSelection(rowsChanged: false)
                return
            }
            switch row(at: indexPath) {
            case let .rest(index), let .less(index):
                actions.showWholeLine(index)
                return
            case let .gap(index), let .gapLess(index):
                // A failed gap's row has its own button.
                if case .failed = rows.gaps[index].state {
                    return
                }
                actions.hidden.toggle(rows.gaps[index])
                return
            case let .gapMore(index):
                actions.hidden.showAll(rows.gaps[index])
                return
            default:
                break
            }
            guard let index = row(at: indexPath).codeLine, !composerHasText else {
                return
            }
            let kind = document.lines[index].kind
            guard kind == .added || kind == .removed || kind == .context else {
                return
            }
            actions.compose(index == composing ? nil : index)
        }

        /// The line being commented on, from the screen, which holds the box.
        func update(composing next: Int?) {
            guard next != composing else {
                return
            }
            table.resetSelection(rowsChanged: false)
            let wasComposing = composing != nil
            composing = next
            highlightLines()
            guard let next, let path = path(ofLine: next) else {
                return
            }
            let indexPath = IndexPath(row: path.row, section: path.section)
            if wasComposing {
                table.safeScroll(to: indexPath, at: .none, animated: true)
            } else {
                followKeyboard()
            }
        }

        /// Soon, not now: this can come while SwiftUI is updating the table, and the screen holds the box.
        func closeComposer() {
            DispatchQueue.main.async { [actions] in actions.compose(nil) }
        }

        private func highlightLines() {
            UIView.animate(withDuration: 0.18) {
                for indexPath in self.table.indexPathsForVisibleRows ?? [] {
                    if let index = self.row(at: indexPath).codeLine {
                        self.table.cellForRow(at: indexPath).map {
                            self.mark($0, line: index, at: indexPath)
                        }
                    }
                }
            }
        }

        /// The line ends up just above the box and the keyboard, which only land once the field has focus.
        private func followKeyboard() {
            keyboardObserver.map(NotificationCenter.default.removeObserver)
            keyboardObserver = NotificationCenter.default.addObserver(
                forName: UIResponder.keyboardDidShowNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let composing = self.composing else {
                        return
                    }
                    if let path = self.path(ofLine: composing) {
                        self.table.safeScroll(
                            to: IndexPath(row: path.row, section: path.section), at: .bottom, animated: true
                        )
                    }
                    self.keyboardObserver.map(NotificationCenter.default.removeObserver)
                    self.keyboardObserver = nil
                }
            }
        }

        /// A half-written comment holds its file open.
        private func toggleFile(_ section: Int) {
            if composingSection == section {
                guard !composerHasText else {
                    return
                }
                closeComposer()
            }
            refold(section) { actions.folds.toggle(rows.files[section].foldID) }
        }

        /// `change` flips the file; this animates what that did. A file folded from its pinned header, read from inside,
        /// folds in place: its header stays where it is on screen and the next file comes up under it, with nothing to fade
        /// or scroll. A long file folds or opens at once too: fading thousands of rows, or the whole diff, flickers.
        private func refold(_ section: Int, change: () -> Void) {
            table.resetSelection()
            let wasCollapsed = isCollapsed(section)
            let paths = rows.files[section].rows.indices.map { IndexPath(row: $0, section: section) }
            let headerTop = table.rectForHeader(inSection: section).minY
            let isPinned = table.contentOffset.y + table.contentInset.top > headerTop
            if isPinned || paths.count > Self.animatedFoldLimit {
                UIView.performWithoutAnimation {
                    change()
                    table.reloadData()
                    table.layoutIfNeeded()
                    if isPinned {
                        table.contentOffset.y = min(headerTop - table.contentInset.top, maxOffsetY)
                    }
                }
            } else {
                table.performBatchUpdates {
                    change()
                    if wasCollapsed, !isCollapsed(section) {
                        table.insertRows(at: paths, with: .fade)
                    } else if !wasCollapsed, isCollapsed(section) {
                        table.deleteRows(at: paths, with: .fade)
                    }
                }
            }
            (table.headerView(forSection: section) as? DiffFileHeader)?.setCollapsed(isCollapsed(section), animated: true)
            // A fold changes how much there is to scroll, maybe to nothing: the bars come back rather than wait for a scroll.
            // Not from a pinned header: the bars would push it down. If nothing is left to scroll, `settleBars` brings them.
            if !isPinned {
                setBarsHidden(false)
            }
        }

        /// As far down as the table scrolls: the last row above the floating controls.
        private var maxOffsetY: CGFloat {
            max(-table.contentInset.top, table.contentSize.height + table.contentInset.bottom - table.bounds.height)
        }

        /// Found by id: a thread's row moves when a comment box opens above it.
        func toggleThread(_ id: String) {
            guard let threadIndex = rows.threads.firstIndex(where: { $0.id == id }) else {
                return
            }
            actions.folds.toggle(id)
            for (section, file) in rows.files.enumerated() {
                guard let stored = file.rows.firstIndex(of: .thread(threadIndex)) else {
                    continue
                }
                let path = IndexPath(row: stored, section: section)
                UIView.animate(withDuration: 0.28) {
                    self.table.performBatchUpdates { self.table.reconfigureRows(at: [path]) }
                }
                return
            }
        }
    }

    extension UITableView {
        /// `scrollToRow`, only to a row this table shows: a folded file's line, or one a reload took away, is skipped.
        @discardableResult
        func safeScroll(to indexPath: IndexPath, at position: ScrollPosition, animated: Bool) -> Bool {
            guard DiffScrollTarget.isShown(
                section: indexPath.section, row: indexPath.row, sections: numberOfSections,
                rowsIn: { numberOfRows(inSection: $0) }
            ) else {
                return false
            }
            scrollToRow(at: indexPath, at: position, animated: animated)
            return true
        }
    }
#endif
