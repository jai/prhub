#if os(iOS)
    import UIKit

    final class DiffTextPosition: UITextPosition {
        let offset: Int

        init(_ offset: Int) {
            self.offset = offset
        }
    }

    final class DiffTextRange: UITextRange {
        let bounds: Range<Int>

        init(_ bounds: Range<Int>) {
            self.bounds = bounds
        }

        override var start: UITextPosition {
            DiffTextPosition(bounds.lowerBound)
        }

        override var end: UITextPosition {
            DiffTextPosition(bounds.upperBound)
        }

        override var isEmpty: Bool {
            bounds.isEmpty
        }
    }

    /// One read-only input for the whole diff. UIKit draws the selection and presents the edit menu.
    /// Its positions survive reuse because they refer to the source, never to a cell.
    final class DiffTextTable: UITableView, UITextSelectionDisplayInteractionDelegate,
        @MainActor UIEditMenuInteractionDelegate
    {
        weak var diff: DiffTableContainer?
        var onContent: (() -> Void)?
        var onContentSize: (() -> Void)?
        private var cachedText: DiffSelectableText?
        private var indexing: Task<Void, Never>?
        private var selectAllWhenReady = false
        private var copyWhenReady = false
        private lazy var display = UITextSelectionDisplayInteraction(textInput: self, delegate: self)
        private lazy var menu = UIEditMenuInteraction(delegate: self)
        private var dragAnchor: Range<Int>?
        private var edgeLink: CADisplayLink?
        private var edgeSpeed: CGFloat = 0
        private var edgePoint = CGPoint.zero
        private var handleOffset = CGPoint.zero
        private var pointerOrigin = CGPoint.zero
        private weak var pointerTouch: UITouch?
        private lazy var selectionDelegate = DiffSelectionGestureDelegate(table: self)

        var handlesPointerClick: Bool {
            pointerTouch != nil
        }

        private lazy var handlePan = UIPanGestureRecognizer(target: self, action: #selector(moveHandle(_:)))
        private var movingStart = false
        private var selection: DiffTextRange?
        private var keyboardAnchor: Int?
        private var firstVisible: IndexPath?
        private var lastVisible: IndexPath?

        /// A secondary click must keep keyboard focus on the container, not summon a keyboard for this input.
        override var canBecomeFirstResponder: Bool {
            false
        }

        override var contentSize: CGSize {
            didSet {
                if contentSize.height != oldValue.height {
                    onContentSize?()
                }
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if selection?.isEmpty == false {
                let paths = indexPathsForVisibleRows
                if firstVisible != paths?.first || lastVisible != paths?.last {
                    if firstVisible == nil || (paths?.first?.row ?? 0) > 5 && (firstVisible?.row ?? 0) <= 5 {
                        NSLog("KEY197 visible at %.6f first=%d", Date().timeIntervalSince1970, diff?.isFirstResponder == true ? 1 : 0)
                    }
                    firstVisible = paths?.first
                    lastVisible = paths?.last
                    display.setNeedsSelectionUpdate()
                }
            }
            if !visibleCells.isEmpty {
                onContent?()
                onContent = nil
            }
        }

        func installSelection(in container: DiffTableContainer) {
            diff = container
            let hold = UILongPressGestureRecognizer(target: self, action: #selector(selectCode(_:)))
            hold.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            // Motion before the hold fails the press, leaving the existing pans free to scroll.
            let pointer = UIPanGestureRecognizer(target: self, action: #selector(selectCode(_:)))
            pointer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
            pointer.allowedScrollTypesMask = []
            let doubleClick = UITapGestureRecognizer(target: self, action: #selector(selectWord(_:)))
            doubleClick.numberOfTapsRequired = 2
            doubleClick.allowedTouchTypes = pointer.allowedTouchTypes
            let singleClick = UITapGestureRecognizer(target: self, action: #selector(comment(_:)))
            singleClick.allowedTouchTypes = pointer.allowedTouchTypes
            singleClick.require(toFail: doubleClick)
            handlePan.allowedTouchTypes = hold.allowedTouchTypes + pointer.allowedTouchTypes
            handlePan.allowedScrollTypesMask = []
            handlePan.maximumNumberOfTouches = 1
            pointer.require(toFail: handlePan)
            for gesture in [hold, pointer, handlePan, singleClick, doubleClick] {
                gesture.delegate = selectionDelegate
                addGestureRecognizer(gesture)
            }
            for gesture in [hold, pointer, handlePan] {
                panGestureRecognizer.require(toFail: gesture)
                container.panGestureRecognizer.require(toFail: gesture)
                container.sidewaysDrag.pan.require(toFail: gesture)
            }
        }

        fileprivate func receive(_ gesture: UIGestureRecognizer, touch: UITouch) -> Bool {
            if pointerTouch !== touch {
                pointerTouch = nil
            }
            if gesture !== handlePan {
                pointerOrigin = touch.location(in: self)
                if gesture is UITapGestureRecognizer {
                    // UITableView normally selects on the first click, before UIKit can recognize the second.
                    guard canSelect(at: pointerOrigin) else { return false }
                    pointerTouch = touch
                }
                return true
            }
            guard let selection, !selection.isEmpty else { return false }
            let point = touch.location(in: self)
            let first = caretRect(for: selection.start)
            let last = caretRect(for: selection.end)
            let leading = CGPoint(x: first.midX, y: first.minY - 5)
            let trailing = CGPoint(x: last.midX, y: last.maxY + 5)
            let left = first.isEmpty ? CGFloat.infinity : hypot(point.x - leading.x, point.y - leading.y)
            let right = last.isEmpty ? CGFloat.infinity : hypot(point.x - trailing.x, point.y - trailing.y)
            guard min(left, right) < 18 else { return false }
            movingStart = left < right
            // Pan translation starts after the recognition threshold. Keep the original grip point so short
            // drags move the handle by the full distance, even across a line boundary.
            let caret = movingStart ? first : last
            handleOffset = CGPoint(x: caret.midX - point.x, y: caret.midY - point.y)
            return true
        }

        @objc private func selectCode(_ gesture: UIGestureRecognizer) {
            let point = gesture.location(in: self)
            switch gesture.state {
            case .began:
                pointerTouch = nil
                let origin = gesture is UIPanGestureRecognizer ? pointerOrigin : point
                guard let position = closestPosition(to: origin) as? DiffTextPosition else { return }
                let anchor = gesture is UIPanGestureRecognizer
                    ? position.offset ..< position.offset : word(at: position)
                dragAnchor = anchor
                edgePoint = CGPoint(x: origin.x, y: origin.y - bounds.minY)
                beginSelection(anchor)
            case .changed, .ended:
                updateDrag(at: point, ended: gesture.state == .ended)
            case .cancelled:
                resetSelection(rowsChanged: false)
            default: break
            }
        }

        @objc private func comment(_: UITapGestureRecognizer) {
            pointerTouch = nil
            guard let path = indexPathForRow(at: pointerOrigin) else { return }
            diff?.tableView(self, didSelectRowAt: path)
        }

        @objc private func selectWord(_ gesture: UITapGestureRecognizer) {
            pointerTouch = nil
            guard let position = closestPosition(to: gesture.location(in: self)) as? DiffTextPosition else { return }
            let word = word(at: position)
            guard !word.isEmpty else {
                resetSelection(rowsChanged: false)
                return
            }
            beginSelection(word)
        }

        private func beginSelection(_ anchor: Range<Int>) {
            if display.view == nil {
                addInteraction(display)
                addInteraction(menu)
            }
            menu.dismissMenu()
            display.isActivated = true
            setSelection(anchor)
            // The enclosing scroll view accepts key commands without asking UIKit for an onscreen keyboard.
            if traitCollection.userInterfaceIdiom == .pad {
                NSLog("KEY197 acquiring at %.6f", Date().timeIntervalSince1970)
                let result = diff?.becomeFirstResponder()
                NSLog("KEY197 acquired at %.6f result=%d first=%d", Date().timeIntervalSince1970, result == true ? 1 : 0, diff?.isFirstResponder == true ? 1 : 0)
            }
        }

        private func word(at position: DiffTextPosition) -> Range<Int> {
            let direction = UITextDirection(rawValue: UITextStorageDirection.forward.rawValue)
            let range = tokenizer.rangeEnclosingPosition(position, with: .word, inDirection: direction)
            return (range as? DiffTextRange)?.bounds ?? position.offset ..< position.offset
        }

        @objc private func moveHandle(_ gesture: UIPanGestureRecognizer) {
            guard let selection else { return }
            if gesture.state == .began {
                pointerTouch = nil
                menu.dismissMenu()
                let edge = movingStart ? selection.bounds.upperBound : selection.bounds.lowerBound
                dragAnchor = edge ..< edge
            }
            let point = gesture.location(in: self)
            let target = CGPoint(x: point.x + handleOffset.x, y: point.y + handleOffset.y)
            updateDrag(at: target, ended: gesture.state == .ended || gesture.state == .cancelled)
        }

        func editMenuInteraction(
            _: UIEditMenuInteraction, menuFor _: UIEditMenuConfiguration, suggestedActions _: [UIMenuElement]
        ) -> UIMenu? {
            let copy = UIAction(title: String(localized: "Copy", comment: "Copy selected diff code")) { [weak self] _ in self?.copy(nil) }
            if code?.isComplete == true, selection?.bounds == 0 ..< length {
                return UIMenu(children: [copy])
            }
            let all = UIAction(
                title: String(localized: "Select All", comment: "Select all visible diff code"), attributes: .keepsMenuPresented
            ) { [weak self] _ in
                self?.selectAll(nil)
            }
            return UIMenu(children: [copy, all])
        }

        func editMenuInteraction(
            _: UIEditMenuInteraction, targetRectFor configuration: UIEditMenuConfiguration
        ) -> CGRect {
            guard let selection else { return CGRect(origin: configuration.sourcePoint, size: .zero) }
            let rect = selectionRects(for: selection).reduce(CGRect.null) { $0.union($1.rect) }
            return rect.isNull ? CGRect(origin: configuration.sourcePoint, size: .zero) : rect.insetBy(dx: 0, dy: -12)
        }

        private func showMenu() {
            guard let selection, !selection.isEmpty else {
                resetSelection(rowsChanged: false)
                return
            }
            let rect = firstRect(for: selection)
            let configuration = UIEditMenuConfiguration(identifier: nil, sourcePoint: CGPoint(x: rect.midX, y: rect.minY))
            menu.presentEditMenu(with: configuration)
        }

        var hasCodeIndex: Bool {
            cachedText != nil
        }

        var code: DiffSelectableText? {
            if cachedText == nil {
                indexCode(around: indexPathsForVisibleRows?.first)
            }
            return cachedText
        }

        func prepareCode(at path: IndexPath) {
            guard selection == nil, cachedText?.isComplete != true, cachedText?.ranges[path] == nil else { return }
            indexCode(around: path)
        }

        private func indexCode(around focus: IndexPath?) {
            guard let diff else { return }
            let visible = diff.rows.files.indices.filter { diff.tableView(self, numberOfRowsInSection: $0) > 0 }
            let nearby = focus ?? visible.first.map { IndexPath(row: 0, section: $0) }
            cachedText = DiffSelectableText(document: diff.document, rows: diff.rows, visibleSections: visible, around: nearby)
        }

        /// The local window and the full index share the same row order. Shift the active endpoints once.
        private func expandCode(to full: DiffSelectableText) {
            let first = cachedText?.paths.first
            cachedText = full
            guard let first, let start = full.ranges[first]?.location else { return }
            if let selection {
                self.selection = DiffTextRange((selection.bounds.lowerBound + start) ..< (selection.bounds.upperBound + start))
            }
            if let anchor = dragAnchor {
                dragAnchor = (anchor.lowerBound + start) ..< (anchor.upperBound + start)
            }
            if let keyboardAnchor {
                self.keyboardAnchor = keyboardAnchor + start
            }
        }

        func resetSelection(rowsChanged: Bool = true) {
            NSLog("KEY197 reset at %.6f first=%d range=%@", Date().timeIntervalSince1970, diff?.isFirstResponder == true ? 1 : 0, String(describing: selection?.bounds))
            stopEdgeScroll()
            indexing?.cancel()
            indexing = nil
            selectAllWhenReady = false
            copyWhenReady = false
            if selection != nil {
                menu.dismissMenu()
                display.isActivated = false
            }
            dragAnchor = nil
            if let diff, diff.isFirstResponder {
                // apple-lint: allow raw-keyboard-dismissal: The read-only selection must relinquish focus before its rows change.
                _ = diff.resignFirstResponder()
            }
            selection = nil
            firstVisible = nil
            lastVisible = nil
            keyboardAnchor = nil
            if rowsChanged {
                cachedText = nil
            }
            for case let cell as DiffLineCell in visibleCells {
                cell.selectionGeometry = nil
            }
        }

        fileprivate func shouldBeginSelection(_ gesture: UIGestureRecognizer) -> Bool {
            if gesture === handlePan {
                return true
            }
            let point = gesture is UILongPressGestureRecognizer ? gesture.location(in: self) : pointerOrigin
            return canSelect(at: point)
        }

        private func canSelect(at point: CGPoint) -> Bool {
            guard let diff, diff.composing == nil, let path = indexPathForRow(at: point),
                  let cell = cellForRow(at: path) as? DiffLineCell,
                  cell.label.convert(cell.label.bounds, to: self).contains(point),
                  let line = diff.row(at: path).codeLine
            else {
                return false
            }
            let kind = diff.document.lines[line].kind
            return kind == .added || kind == .removed || kind == .context
        }

        var selectionCommands: [UIKeyCommand]? {
            guard selection != nil else { return nil }
            let arrows = [UIKeyCommand.inputLeftArrow, UIKeyCommand.inputRightArrow,
                          UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow].map {
                let command = UIKeyCommand(input: $0, modifierFlags: .shift, action: #selector(DiffTableContainer.extendSelection(_:)))
                command.wantsPriorityOverSystemBehavior = true
                return command
            }
            let copy = UIKeyCommand(input: "c", modifierFlags: .command, action: #selector(copy(_:)))
            let all = UIKeyCommand(input: "a", modifierFlags: .command, action: #selector(selectAll(_:)))
            copy.wantsPriorityOverSystemBehavior = true
            all.wantsPriorityOverSystemBehavior = true
            return arrows + [copy, all]
        }

        func extend(_ command: UIKeyCommand) {
            guard let selection, let key = command.input else { return }
            let direction: UITextLayoutDirection
            switch key {
            case UIKeyCommand.inputLeftArrow: direction = .left
            case UIKeyCommand.inputRightArrow: direction = .right
            case UIKeyCommand.inputUpArrow: direction = .up
            case UIKeyCommand.inputDownArrow: direction = .down
            default: return
            }
            let backward = direction == .left || direction == .up
            let bounds = selection.bounds
            let anchor = keyboardAnchor ?? (backward ? bounds.upperBound : bounds.lowerBound)
            let head = anchor == bounds.lowerBound ? bounds.upperBound : bounds.lowerBound
            guard let next = position(from: DiffTextPosition(head), in: direction, offset: 1) as? DiffTextPosition
            else { return }
            setSelection(min(anchor, next.offset) ..< max(anchor, next.offset))
            keyboardAnchor = anchor
            if let code, let index = code.rowIndex(at: next.offset), cellForRow(at: code.paths[index]) == nil {
                safeScroll(to: code.paths[index], at: .none, animated: false)
            }
        }

        override func copy(_: Any?) {
            NSLog("KEY197 copy at %.6f first=%d range=%@", Date().timeIntervalSince1970, diff?.isFirstResponder == true ? 1 : 0, String(describing: selection?.bounds))
            if selectAllWhenReady {
                copyWhenReady = true
                return
            }
            guard let selection, !selection.isEmpty, let text = text(in: selection) else { return }
            UIPasteboard.general.string = text
        }

        override func selectAll(_: Any?) {
            NSLog("KEY197 all at %.6f first=%d range=%@", Date().timeIntervalSince1970, diff?.isFirstResponder == true ? 1 : 0, String(describing: selection?.bounds))
            guard code?.isComplete == false else {
                selectIndexedText()
                return
            }
            selectAllWhenReady = true
            startIndexing()
        }

        /// A press can use its small window immediately. A drag or keyboard action never waits for the full diff.
        private func startIndexing() {
            guard indexing == nil, let diff, cachedText?.isComplete == false else { return }
            let visible = diff.rows.files.indices.filter { diff.tableView(self, numberOfRowsInSection: $0) > 0 }
            let document = diff.document
            let rows = diff.rows
            indexing = Task { [weak self] in
                let full = await DiffSelectableText.full(document: document, rows: rows, visibleSections: visible)
                guard let self, let full, !Task.isCancelled else { return }
                indexing = nil
                expandCode(to: full)
                if selectAllWhenReady {
                    let copyRequested = copyWhenReady
                    selectIndexedText()
                    if copyRequested {
                        copy(nil)
                    }
                } else {
                    if dragAnchor != nil {
                        extendDrag(to: CGPoint(x: edgePoint.x, y: edgePoint.y + bounds.minY))
                    }
                    display.setNeedsSelectionUpdate()
                }
            }
        }

        private func selectIndexedText() {
            setSelection(0 ..< length)
            menu.reloadVisibleMenu()
        }

        private func setSelection(_ bounds: Range<Int>) {
            selectAllWhenReady = false
            copyWhenReady = false
            guard selection?.bounds != bounds else { return }
            selectedTextRange = DiffTextRange(bounds)
            display.setNeedsSelectionUpdate()
        }

        var selectedTextRange: UITextRange? {
            get { selection }
            set {
                selection = newValue as? DiffTextRange
                keyboardAnchor = nil
                if selection != nil {
                    startIndexing()
                }
            }
        }

        weak var inputDelegate: (any UITextInputDelegate)?
        lazy var tokenizer: any UITextInputTokenizer = UITextInputStringTokenizer(textInput: self)
        var selectionAffinity: UITextStorageDirection = .forward
        var markedTextStyle: [NSAttributedString.Key: Any]?
        private var length: Int {
            code?.string.length ?? 0
        }
    }

    /// UIKit owns the scroll view's pan delegate. Only the five selection gestures use this delegate.
    @MainActor
    private final class DiffSelectionGestureDelegate: NSObject, UIGestureRecognizerDelegate {
        private weak var table: DiffTextTable?

        init(table: DiffTextTable) {
            self.table = table
        }

        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            table?.shouldBeginSelection(gesture) == true
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            table?.receive(gesture, touch: touch) == true
        }

        /// The table's own tap recognizer can finish while a single click waits for the second click.
        func gestureRecognizer(
            _ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            guard let tap = gesture as? UITapGestureRecognizer, tap.numberOfTapsRequired == 1 else { return false }
            return other is UITapGestureRecognizer || other is UILongPressGestureRecognizer
        }
    }

    extension DiffTextTable {
        private func updateDrag(at point: CGPoint, ended: Bool) {
            extendDrag(to: point)
            if ended {
                stopEdgeScroll()
                dragAnchor = nil
                showMenu()
            } else {
                updateEdgeScroll(at: point)
            }
        }

        private func extendDrag(to point: CGPoint) {
            guard let position = closestPosition(to: point) as? DiffTextPosition, let anchor = dragAnchor else { return }
            let target = position.offset
            setSelection(min(target, anchor.lowerBound) ..< max(target, anchor.upperBound))
        }

        /// Hold the grip in viewport coordinates while the rows move beneath it.
        private func updateEdgeScroll(at point: CGPoint) {
            let margin: CGFloat = 36
            let top = adjustedContentInset.top + sectionHeaderHeight
            let bottom = bounds.height - adjustedContentInset.bottom
            edgePoint = CGPoint(x: point.x, y: point.y - bounds.minY)
            let above = min(0, edgePoint.y - top - margin)
            let below = max(0, edgePoint.y - bottom + margin)
            let fraction = max(-1, min(1, (above + below) / margin))
            edgeSpeed = fraction * 360
            guard edgeSpeed != 0 else {
                stopEdgeScroll()
                return
            }
            guard edgeLink == nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(scrollAtEdge(_:)))
            link.add(to: .main, forMode: .common)
            edgeLink = link
        }

        @objc private func scrollAtEdge(_ link: CADisplayLink) {
            guard window != nil, dragAnchor != nil else {
                stopEdgeScroll()
                return
            }
            let elapsed = CGFloat(link.targetTimestamp - link.timestamp)
            let top = -adjustedContentInset.top
            let bottom = max(top, contentSize.height + adjustedContentInset.bottom - bounds.height)
            let next = max(top, min(bottom, contentOffset.y + edgeSpeed * elapsed))
            guard next != contentOffset.y else {
                stopEdgeScroll()
                return
            }
            contentOffset.y = next
            layoutIfNeeded()
            extendDrag(to: CGPoint(x: edgePoint.x, y: edgePoint.y + bounds.minY))
        }

        private func stopEdgeScroll() {
            edgeLink?.invalidate()
            edgeLink = nil
        }
    }

    extension DiffTextTable: UITextInput {
        var textInputView: UIView {
            self
        }

        var hasText: Bool {
            length > 0
        }

        var markedTextRange: UITextRange? {
            nil
        }

        var beginningOfDocument: UITextPosition {
            DiffTextPosition(0)
        }

        var endOfDocument: UITextPosition {
            DiffTextPosition(length)
        }

        // UITextInput also requires the editing operations for noneditable interactions.
        func insertText(_: String) {}
        func deleteBackward() {}
        func replace(_: UITextRange, withText _: String) {}
        func setMarkedText(_: String?, selectedRange _: NSRange) {}
        func unmarkText() {}
        func setBaseWritingDirection(_: NSWritingDirection, for _: UITextRange) {}
        func baseWritingDirection(for _: UITextPosition, in _: UITextStorageDirection) -> NSWritingDirection {
            .leftToRight
        }

        func text(in range: UITextRange) -> String? {
            guard let bounds = (range as? DiffTextRange)?.bounds, bounds.upperBound <= length else { return nil }
            return code?.string.substring(with: NSRange(bounds))
        }

        func textRange(from: UITextPosition, to destination: UITextPosition) -> UITextRange? {
            guard let start = from as? DiffTextPosition, let end = destination as? DiffTextPosition else { return nil }
            return DiffTextRange(min(start.offset, end.offset) ..< max(start.offset, end.offset))
        }

        func position(from position: UITextPosition, offset: Int) -> UITextPosition? {
            guard let start = position as? DiffTextPosition else { return nil }
            let next = start.offset + offset
            return (0 ... length).contains(next) ? DiffTextPosition(next) : nil
        }

        func position(from position: UITextPosition, in direction: UITextLayoutDirection, offset: Int) -> UITextPosition? {
            guard let start = position as? DiffTextPosition else { return nil }
            switch direction {
            case .left, .right:
                guard let text = code?.string else { return nil }
                var index = start.offset
                let backwards = (direction == .left) != (offset < 0)
                for _ in 0 ..< abs(offset) {
                    if backwards {
                        guard index > 0 else { return nil }
                        index = text.rangeOfComposedCharacterSequence(at: index - 1).location
                    } else {
                        guard index < text.length else { return nil }
                        index = NSMaxRange(text.rangeOfComposedCharacterSequence(at: index))
                    }
                }
                return DiffTextPosition(index)
            case .up, .down:
                return verticalPosition(from: start.offset, rows: direction == .up ? -offset : offset)
            @unknown default:
                return nil
            }
        }

        func compare(_ position: UITextPosition, to other: UITextPosition) -> ComparisonResult {
            let distance = offset(from: position, to: other)
            if distance == 0 {
                return .orderedSame
            }
            return distance > 0 ? .orderedAscending : .orderedDescending
        }

        func offset(from: UITextPosition, to destination: UITextPosition) -> Int {
            guard let first = from as? DiffTextPosition, let last = destination as? DiffTextPosition else { return 0 }
            return last.offset - first.offset
        }

        func position(within range: UITextRange, farthestIn direction: UITextLayoutDirection) -> UITextPosition? {
            direction == .left || direction == .up ? range.start : range.end
        }

        func characterRange(byExtending position: UITextPosition, in direction: UITextLayoutDirection) -> UITextRange? {
            guard let other = self.position(from: position, in: direction, offset: 1) else { return nil }
            return textRange(from: position, to: other)
        }

        func characterRange(at point: CGPoint) -> UITextRange? {
            guard let position = closestPosition(to: point) as? DiffTextPosition, position.offset < length,
                  let characters = code?.string.rangeOfComposedCharacterSequence(at: position.offset),
                  let bounds = Range(characters)
            else { return nil }
            return DiffTextRange(bounds)
        }

        func closestPosition(to point: CGPoint, within range: UITextRange) -> UITextPosition? {
            guard let target = closestPosition(to: point) as? DiffTextPosition,
                  let bounds = (range as? DiffTextRange)?.bounds
            else { return nil }
            return DiffTextPosition(min(bounds.upperBound, max(bounds.lowerBound, target.offset)))
        }
    }
#endif
