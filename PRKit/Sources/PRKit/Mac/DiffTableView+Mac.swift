#if os(macOS)
    import AppKit
    import PRKitCore
    import PRKitDesign
    import SwiftUI

    /// The phone's diff table, drawn by AppKit: one list of every file's header and rows. Long lines wrap in the window's
    /// width (`DiffRows.wraps`), a very long one as several rows; with wrapping off the list is wider than the window and
    /// code scrolls sideways. Threads, drafts and the comment box stay as wide as the window, held in view as the list moves.
    /// A click on a code line highlights it and opens the box under it.
    struct DiffTableView: NSViewRepresentable {
        let document: DiffDocument
        let rows: DiffRows
        let viewed: Set<String>
        let jump: DiffJump?
        let composing: Int?
        /// For the phone, whose diff runs under its bars.
        let topInset: CGFloat
        let font: DiffFont
        var lineNumbers: DiffLineNumbers = .standard
        let onContent: () -> Void
        let actions: DiffActions

        func makeNSView(context _: Context) -> DiffTableContainer {
            let container = DiffTableContainer(
                document: document, rows: rows, viewed: viewed, font: font, onContent: onContent, actions: actions
            )
            container.update(font: font, lineNumbers: lineNumbers)
            return container
        }

        func updateNSView(_ nsView: DiffTableContainer, context _: Context) {
            nsView.update(font: font, lineNumbers: lineNumbers)
            nsView.update(document: document, rows: rows)
            nsView.update(viewed: viewed)
            nsView.update(composing: composing)
            nsView.update(jump: jump)
        }
    }

    final class DiffTableContainer: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
        enum Item: Equatable {
            case header(Int)
            /// A row of a file as drawn: the comment box counts as one.
            case row(section: Int, row: Int)
        }

        let table = ClickableTableView()
        /// Taken with each new `rows`: a sync brings a new diff, and rows of it index lines this one may not have.
        private(set) var document: DiffDocument
        var rows: DiffRows
        var viewed: Set<String>
        private(set) var metrics: DiffMetrics
        private var lastJump: DiffJump?
        let actions: DiffActions
        private var onContent: (() -> Void)?
        /// The line of the document being commented on.
        var composing: Int?
        var items: [Item] = []
        /// Threads, drafts and the box, by id: each keeps its SwiftUI state, a half-typed reply included, while it lives.
        var hosted: [String: HostedRow] = [:]
        /// The window's width less the margins, which every hosted row is laid out to.
        let hostedWidth = HostedWidth()
        /// By file, so a fold or a viewed mark turns the one on screen.
        var headers: [Int: DiffFileHeaderView] = [:]
        /// Wrapped rows' heights, by line and piece, at `wrapWidth`: measured once each.
        private var wrapHeights: [WrapKey: CGFloat] = [:]
        private var wrapWidth: CGFloat = 0
        /// Measures a wrapped row as its label will draw it.
        private let wrapSizer = DiffLineView.wrappingLabel()

        private struct WrapKey: Hashable {
            let line: Int
            let piece: Int
        }

        init(
            document: DiffDocument, rows: DiffRows, viewed: Set<String>, font: DiffFont,
            onContent: @escaping () -> Void, actions: DiffActions
        ) {
            self.document = document
            self.rows = rows
            self.viewed = viewed
            self.actions = actions
            self.onContent = onContent
            metrics = DiffMetrics(font)
            super.init(frame: .zero)
            hasVerticalScroller = true
            hasHorizontalScroller = true
            autohidesScrollers = true
            // The code stops at its edges, as on the phone: a sideways rubber band would pull it off the window's edge.
            horizontalScrollElasticity = .none
            drawsBackground = false
            // Room to read the last line above the floating controls, as the phone's table leaves.
            automaticallyAdjustsContentInsets = false
            contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: DiffStyle.controlsClearance, right: 0)
            let column = NSTableColumn(identifier: .init("diff"))
            table.addTableColumn(column)
            table.headerView = nil
            table.style = .plain
            table.intercellSpacing = .zero
            table.backgroundColor = .clear
            table.selectionHighlightStyle = .none
            table.columnAutoresizingStyle = .noColumnAutoresizing
            table.floatsGroupRows = true
            table.dataSource = self
            table.delegate = self
            table.diff = self
            table.onClick = { [weak self] in self?.clicked($0) }
            documentView = table
            contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(
                self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: contentView
            )
            rebuild()
            table.reloadData()
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("not used from a storyboard")
        }

        // MARK: - Updates from the screen

        /// A new font, text size, or line-number gutter mode: the code and headers redraw where the reader was.
        func update(font: DiffFont, lineNumbers: DiffLineNumbers? = nil) {
            let nextLineNumbers = lineNumbers ?? metrics.lineNumbers
            let next = DiffMetrics(font, lineNumbers: nextLineNumbers)
            guard next.font != metrics.font || next.scale != metrics.scale || next.lineNumbers != metrics.lineNumbers else {
                return
            }
            metrics = next
            headers = [:]
            wrapHeights.removeAll()
            if window != nil {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.25
                    table.animator().reloadData()
                }
            } else {
                table.reloadData()
            }
            tile()
        }

        /// After a post or a sync: the new threads, or the new diff, fade in, with the scroll position kept.
        func update(document: DiffDocument, rows: DiffRows) {
            guard rows.stamp != self.rows.stamp else {
                return
            }
            let rewraps = rows.wraps != self.rows.wraps
            // Opening a composer can rebuild the same rows. Keep the caret for a subsequent Shift-click.
            if table.selection != nil, !matchesSelectionSource(document, rows: rows) {
                table.resetSelection()
            }
            self.document = document
            self.rows = rows
            wrapHeights.removeAll()
            if let composing, path(ofLine: composing) == nil {
                // The new diff may be shorter: the box's line is gone, so nothing may look it up before it closes.
                if !document.lines.indices.contains(composing) {
                    self.composing = nil
                }
                closeComposer()
            }
            // A gap whose file could not be read is a hosted row too.
            let failed = rows.gaps.filter { $0.state != .open && $0.state != .closed && $0.state != .loading }
                .map(\.failureID)
            let ids = Set(rows.threads.map(\.id) + rows.pending.map(\.id) + (rows.note.map { [$0.id] } ?? []) + failed)
            hosted = hosted.filter { ids.contains($0.key) }
            headers = [:]
            rebuild()
            table.reloadData()
            if rewraps {
                // Wrapped, there is nothing to the side: back to the left edge, and the list to the window's width.
                contentView.scroll(to: NSPoint(x: 0, y: contentView.bounds.minY))
                tile()
            }
        }

        private func matchesSelectionSource(_ next: DiffDocument, rows nextRows: DiffRows) -> Bool {
            document.data == next.data && document.texts.mapValues(\.data) == next.texts.mapValues(\.data)
                && rows.wraps == nextRows.wraps && rows.files.map(\.rows) == nextRows.files.map(\.rows)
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
            contentView.scroll(to: NSPoint(x: 0, y: contentView.bounds.minY))
            if let target = lineToShow(jump, in: section), let index = items.firstIndex(of: target) {
                let middle = table.rect(ofRow: index).midY - contentView.bounds.height / 2
                scrollTable(toY: middle)
                return
            }
            if let header = items.firstIndex(of: .header(section)) {
                scrollTable(toY: table.rect(ofRow: header).minY)
            }
        }

        /// A pending comment's card, whole: the least scroll that shows all of it, its foot above the room kept for the
        /// floating controls. Once the card has its new height: GitHub's reason and its buttons fold in, and a closed
        /// box folds away.
        private func reveal(pending id: String) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self, let place = rows.place(ofPending: id),
                      let index = items.firstIndex(of: .row(section: place.file, row: place.row))
                else {
                    return
                }
                let card = table.rect(ofRow: index)
                let seen = contentView.bounds
                if card.maxY > seen.maxY - DiffStyle.controlsClearance {
                    scrollTable(toY: min(card.minY, card.maxY + DiffStyle.controlsClearance - seen.height))
                } else if card.minY < seen.minY {
                    scrollTable(toY: card.minY)
                }
            }
        }

        func scrollTable(toY top: CGFloat) {
            // As far as the last row's foot above the room kept for the floating controls.
            let end = max(table.bounds.height + contentInsets.bottom - contentView.bounds.height, 0)
            let target = min(max(top, 0), end)
            // Already there: no glide, which would hold the list in place for its length and take back a scroll made
            // in it (test-ui-mac, jai/prhub#214).
            guard abs(target - contentView.bounds.minY) >= 1 else {
                return
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.3
                contentView.animator().setBoundsOrigin(NSPoint(x: 0, y: target))
            }
            reflectScrolledClipView(contentView)
        }

        /// Yellow for the line being commented on. A key line keeps its own ground: its number cell marks it, and the
        /// one being looked at has its note under it.
        func fill(forLine line: Int) -> NSColor {
            line == composing ? DiffStyle.selectedLine : DiffStyle.background(document.lines[line].kind)
        }

        // MARK: - Layout

        /// A scroll view lays its parts out here, not in `layout()`: on every resize of the window.
        override func tile() {
            super.tile()
            let codeWidth = CGFloat(DiffDocument.columns + 2) * metrics.columnWidth
            let width = rows.wraps ? contentView.bounds.width
                : max(contentView.bounds.width, codeWidth + metrics.codeX(digits: document.lineNumberDigits))
            if let column = table.tableColumns.first, column.width != width {
                column.width = width
            }
            if rows.wraps, wrapWidth != width {
                // A new width: wrapped lines break elsewhere, so every row's height is asked for again.
                wrapWidth = width
                wrapHeights.removeAll()
                table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0 ..< table.numberOfRows))
            }
            let rowWidth = max(contentView.bounds.width - DiffStyle.threadInset * 2, 200)
            if hostedWidth.value != rowWidth {
                hostedWidth.value = rowWidth
                remeasureAll()
            }
            pinToVisibleWidth()
            if let onContent, table.numberOfRows > 0 {
                self.onContent = nil
                onContent()
            }
        }

        @objc private func scrolled() {
            pinToVisibleWidth()
        }

        /// Headers and hosted rows sit where the window is, in the list's sideways scroll.
        private func pinToVisibleWidth() {
            let visible = contentView.bounds
            let views = table.subviews + contentView.subviews.filter { $0 !== table }
            for rowView in views {
                for case let pinned as PinnedToWindow in rowView.subviews {
                    pinned.pin(offsetX: visible.minX, width: visible.width)
                }
            }
        }

        /// The code's room when lines wrap; nil when they scroll, or before the list has a width.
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
            guard let wrap, !wrap.isOneRow(line: line, piece: piece, of: document) else {
                return metrics.rowHeight
            }
            let key = WrapKey(line: line, piece: piece)
            if let height = wrapHeights[key] {
                return height
            }
            let text = wrap.text(line: line, piece: piece, of: document)
            wrapSizer.lineBreakMode = DiffWrap.lineBreakMode(of: text)
            wrapSizer.attributedStringValue = text
            let room = NSRect(x: 0, y: 0, width: wrap.width, height: DiffWrap.unbounded)
            let whole = wrap.height(fitting: wrapSizer.cell?.cellSize(forBounds: room).height ?? 0)
            let height = wrap.height(whole, isCut: rows.cut.contains(line))
            wrapHeights[key] = height
            return height
        }

        // MARK: - Rows

        /// Every file's header, then its rows when it's open.
        func rebuild() {
            let next = rows.files.indices.flatMap { section -> [Item] in
                [.header(section)] + (0 ..< rowCount(section)).map { .row(section: section, row: $0) }
            }
            if next != items {
                table.resetSelection()
            }
            items = next
        }

        private func rowCount(_ section: Int) -> Int {
            guard !isCollapsed(section) else {
                return 0
            }
            return rows.files[section].rows.count
        }

        var composingSection: Int? {
            composing.map { document.lines[$0].file }
        }

        var composerHasText: Bool {
            composing.map { !actions.text(document.lines[$0]).wrappedValue.allSatisfy(\.isWhitespace) } ?? false
        }

        func path(ofLine index: Int) -> IndexPath? {
            guard document.lines.indices.contains(index), rows.files.indices.contains(document.lines[index].file) else {
                return nil
            }
            let section = document.lines[index].file
            return rows.files[section].rows.firstIndex(of: .line(index)).map { IndexPath(item: $0, section: section) }
        }

        /// A viewed file starts folded, as on GitHub, and a click on its header still opens it.
        func isCollapsed(_ section: Int) -> Bool {
            let file = rows.files[section]
            return viewed.contains(file.path) != actions.folds.isFlipped(file.foldID)
        }

        func row(section: Int, row: Int) -> DiffRows.Row {
            rows.files[section].rows[row]
        }

        func numberOfRows(in _: NSTableView) -> Int {
            items.count
        }

        func tableView(_: NSTableView, isGroupRow row: Int) -> Bool {
            if case .header = items[row] {
                return true
            }
            return false
        }

        func tableView(_: NSTableView, shouldSelectRow _: Int) -> Bool {
            false
        }

        func tableView(_: NSTableView, heightOfRow row: Int) -> CGFloat {
            switch items[row] {
            case .header:
                return metrics.fileHeaderHeight
            case let .row(section, index):
                switch self.row(section: section, row: index) {
                case let .line(line): return codeRowHeight(line: line, piece: 0)
                case let .piece(line, piece): return codeRowHeight(line: line, piece: piece)
                case .rest, .less, .gapMore, .gapLess: return metrics.rowHeight + Space.sm
                case let .gap(gap):
                    guard case .failed = rows.gaps[gap].state else {
                        return metrics.rowHeight + Space.sm
                    }
                case .thread, .draft, .note: break
                }
                let height = hostedID(section: section, row: index).flatMap { hosted[$0]?.height }
                    ?? hostedRow(section: section, row: index)?.height ?? 0
                return height + DiffStyle.threadInset * 2
            }
        }

        func tableView(_: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let rowView = DiffRowView()
            if case let .row(section, index) = items[row] {
                switch self.row(section: section, row: index) {
                case let .line(line), let .piece(line, _): rowView.fill = fill(forLine: line)
                case let .rest(line), let .less(line): rowView.fill = DiffStyle.background(document.lines[line].kind)
                case let .gap(gap): rowView.fill = gapFill(rows.gaps[gap])
                case .gapMore, .gapLess: rowView.fill = DiffStyle.background(.hunk)
                case .thread, .draft, .note: break
                }
            }
            return rowView
        }

        func tableView(_: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
            switch items[row] {
            case let .header(section):
                return headerView(section)
            case let .row(section, index):
                switch self.row(section: section, row: index) {
                case let .line(line): return lineView(line, row: row)
                case let .piece(line, piece): return lineView(line, piece: piece, row: row)
                case let .rest(line): return restView(line)
                case let .less(line): return restView(line, isLess: true)
                case let .gapMore(gap): return gapView(rows.gaps[gap], part: "more")
                case let .gapLess(gap): return gapView(rows.gaps[gap], part: "less")
                case let .gap(gap):
                    guard case .failed = rows.gaps[gap].state else {
                        return gapView(rows.gaps[gap])
                    }
                case .thread, .draft, .note: break
                }
                return hostedRow(section: section, row: index).map { host in
                    let cell = HostedCell(host: host)
                    cell.pin(offsetX: contentView.bounds.minX, width: contentView.bounds.width)
                    return cell
                }
            }
        }
    }

    /// Holds one row's background: a code line's colour, or yellow while it's being commented on.
    /// Says which row a click landed on. The table's own action only comes for rows it may select, and none may be.
    final class ClickableTableView: NSTableView {
        var onClick: (Int) -> Void = { _ in }

        weak var diff: DiffTableContainer?
        var selection: DiffSelection? {
            didSet {
                repaintSelection(active: hasFocus)
            }
        }

        private var pendingClick: DispatchWorkItem?
        private var initialWord: ClosedRange<DiffPosition>?

        private(set) var hasFocus = false

        private func repaintSelection(active: Bool) {
            hasFocus = active
            enumerateAvailableRowViews { _, row in
                self.cell(at: row)?.highlight(self.selection, row: row, active: active)
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.didUpdateNotification, object: nil)
            if let window {
                center.addObserver(self, selector: #selector(updateFocus), name: NSWindow.didUpdateNotification, object: window)
            }
            updateFocus()
        }

        @objc private func updateFocus() {
            let active = window?.firstResponder === self && window?.isKeyWindow == true
            if active != hasFocus {
                repaintSelection(active: active)
            }
        }

        func resetSelection() {
            pendingClick?.cancel()
            selection = nil
            initialWord = nil
        }

        private func cell(at row: Int) -> DiffLineView? {
            guard row >= 0, row < numberOfRows else {
                return nil
            }
            return view(atColumn: 0, row: row, makeIfNecessary: false) as? DiffLineView
        }

        override func mouseDown(with event: NSEvent) {
            pendingClick?.cancel()
            let point = convert(event.locationInWindow, from: nil)
            let clicked = row(at: point)
            guard let window, let cell = cell(at: clicked), diff?.code(at: clicked) != nil
            else {
                resetSelection()
                super.mouseDown(with: event)
                onClick(clicked)
                return
            }
            window.makeFirstResponder(self)
            updateFocus()
            let clearing = selection.map { $0.anchor != $0.head } ?? false
            let range = positions(in: cell, row: clicked, point: point, clicks: event.clickCount)
            let extend = event.modifierFlags.contains(.shift)
            if !extend || initialWord == nil {
                initialWord = range
            }
            let initial = initialWord ?? range
            extendSelection(from: initial, to: range)
            let dragged = trackDrag(from: initial, start: point, in: window, clicks: event.clickCount)
            guard !dragged, !clearing, !extend, event.clickCount == 1 else {
                return
            }

            // A second click must still find the same word, before a single click opens the comment box.
            let work = DispatchWorkItem { [weak self, weak window] in
                guard let self, window?.firstResponder === self else {
                    return
                }
                self.onClick(clicked)
            }
            pendingClick = work
            DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: work)
        }

        private func positions(in cell: DiffLineView, row: Int, point: NSPoint, clicks: Int) -> ClosedRange<DiffPosition> {
            if clicks >= 3, let range = diff?.lineRange(at: row) {
                return range
            }
            let offsets = cell.offsets(at: cell.label.convert(point, from: self), clicks: clicks)
            return DiffPosition(row: row, offset: offsets.lowerBound) ... DiffPosition(row: row, offset: offsets.upperBound)
        }

        private func trackDrag(
            from initial: ClosedRange<DiffPosition>, start: NSPoint, in window: NSWindow, clicks: Int
        ) -> Bool {
            var dragged = false
            var outside: NSEvent?
            while selection != nil {
                let next = window.nextEvent(
                    matching: [.leftMouseDragged, .leftMouseUp],
                    until: outside == nil ? .distantFuture : Date(timeIntervalSinceNow: 0.05),
                    inMode: .eventTracking, dequeue: true
                )
                guard let event = next ?? outside, event.type == .leftMouseDragged else {
                    break
                }
                let point = convert(event.locationInWindow, from: nil)
                guard dragged || hypot(point.x - start.x, point.y - start.y) >= 3 else {
                    continue
                }
                dragged = true
                outside = visibleRect.contains(point) ? nil : event
                autoscroll(with: event)
                let pointInTable = convert(event.locationInWindow, from: nil)
                let visible = visibleRect
                let visibleY = min(max(pointInTable.y, visible.minY), visible.maxY - 1)
                let index = row(at: NSPoint(x: visible.midX, y: visibleY))
                if let cell = cell(at: index), diff?.code(at: index) != nil {
                    extendSelection(from: initial, to: positions(in: cell, row: index, point: pointInTable, clicks: clicks))
                }
            }
            return dragged || selection == nil
        }

        private func extendSelection(from initial: ClosedRange<DiffPosition>, to target: ClosedRange<DiffPosition>) {
            let backwards = target.lowerBound < initial.lowerBound
            let anchor = backwards ? initial.upperBound : initial.lowerBound
            let head = backwards ? target.lowerBound : max(target.upperBound, initial.upperBound)
            selection = DiffSelection(anchor: anchor, head: head)
        }

        override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
            switch item.action {
            case #selector(copy(_:)): return selection.map { $0.anchor != $0.head } ?? false
            case #selector(selectAll(_:)):
                guard let diff else { return false }
                return diff.items.indices.contains { diff.code(at: $0) != nil }
            default: return super.validateUserInterfaceItem(item)
            }
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            let index = row(at: convert(event.locationInWindow, from: nil))
            guard let selection, selection.anchor != selection.head, diff?.code(at: index) != nil,
                  (selection.range.lowerBound.row ... selection.range.upperBound.row).contains(index)
            else { return super.menu(for: event) }
            let menu = NSMenu()
            let item = menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
            item.target = self
            return menu
        }

        override func selectAll(_: Any?) {
            pendingClick?.cancel()
            guard let diff, let first = diff.items.indices.first(where: { diff.code(at: $0) != nil }),
                  let last = diff.items.indices.last(where: { diff.code(at: $0) != nil })
            else { return }
            let anchor = DiffPosition(row: first, offset: 0)
            initialWord = anchor ... anchor
            selection = DiffSelection(
                anchor: anchor,
                head: DiffPosition(row: last, offset: Int.max)
            )
        }

        @objc func copy(_: Any?) {
            copySelection(to: .general)
        }

        func copySelection(to board: NSPasteboard) {
            guard let diff, let selection, selection.anchor != selection.head else {
                return
            }
            let text = diff.selectedCode(selection)
            guard !text.isEmpty else { return }
            board.clearContents()
            board.setString(text, forType: .string)
        }
    }

    /// Its own colour, not `backgroundColor`, which the table sets back to its own on every row it adds.
    final class DiffRowView: NSTableRowView {
        var fill: NSColor = .clear {
            didSet { needsDisplay = true }
        }

        override func drawBackground(in dirtyRect: NSRect) {
            fill.setFill()
            dirtyRect.fill(using: .sourceOver)
        }
    }

    /// A view laid out against the window, not the list: the list is wider than the window.
    protocol PinnedToWindow: NSView {
        func pin(offsetX: CGFloat, width: CGFloat)
    }
#endif
