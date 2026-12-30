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

    /// One read-only input for the whole diff. UIKit owns selection gestures, handles and the edit menu.
    /// Its positions survive reuse because they refer to the source, never to a cell.
    final class DiffTextTable: UITableView, UITextInput, UITextInteractionDelegate {
        weak var diff: DiffTableContainer?
        var onContent: (() -> Void)?
        var onContentSize: (() -> Void)?
        private var cachedText: DiffSelectableText?
        let interactionHost = UIView()
        private let interaction = UITextInteraction(for: .nonEditable)
        private var selection: DiffTextRange?
        private var keyboardAnchor: Int?
        private var selectionViewport = CGRect.null

        override var contentSize: CGSize {
            didSet {
                if contentSize.height != oldValue.height {
                    onContentSize?()
                }
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if selection?.isEmpty == false, bounds != selectionViewport {
                selectionViewport = bounds
                inputDelegate?.selectionWillChange(self)
                inputDelegate?.selectionDidChange(self)
            }
            if !visibleCells.isEmpty {
                onContent?()
                onContent = nil
            }
        }

        func installSelection(in container: DiffTableContainer) {
            diff = container
            interaction.textInput = self
            interaction.delegate = self
            interactionHost.addInteraction(interaction)
            NSLog("GESTURE197 install %@", String(describing: interaction.gesturesForFailureRequirements.map { type(of: $0) }))
            for gesture in interaction.gesturesForFailureRequirements {
                gesture.addTarget(self, action: #selector(trace(_:)))
            }
            panGestureRecognizer.addTarget(self, action: #selector(trace(_:)))
            let press = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
            press.delegate = self
            if ProcessInfo.processInfo.arguments.contains("-Focus197") {
                interactionHost.addGestureRecognizer(press)
                panGestureRecognizer.require(toFail: press)
                container.panGestureRecognizer.require(toFail: press)
                container.sidewaysDrag.pan.require(toFail: press)
            }
        }

        @objc private func held(_ press: UILongPressGestureRecognizer) {
            let point = press.location(in: self)
            NSLog("GESTURE197 held %ld %@", press.state.rawValue, NSCoder.string(for: point))
            guard let position = closestPosition(to: point) as? DiffTextPosition else { return }
            if press.state == .began {
                guard let word = tokenizer.rangeEnclosingPosition(position, with: .word, inDirection: UITextStorageDirection.forward.rawValue) as? DiffTextRange else { return }
                _ = becomeFirstResponder()
                setSelection(word.bounds)
                NSLog("GESTURE197 begin selection delegate %@ word %@", String(describing: inputDelegate), String(describing: word.bounds))
            } else if press.state == .changed || press.state == .ended, let start = selection?.bounds.lowerBound {
                setSelection(min(start, position.offset) ..< max(start, position.offset))
            }
        }

        private var tracedHit = false

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            let hit = super.hitTest(point, with: event)
            guard let hit, !tracedHit, let path = indexPathForRow(at: point),
                  let cell = cellForRow(at: path) as? DiffLineCell, cell.accessibilityIdentifier == "diff-line-5" else {
                return hit
            }
            tracedHit = true
            NSLog("GESTURE197 hit %@ input %@ interaction %@",
                  String(describing: type(of: hit)), String(interaction.textInput === self), String(interaction.view === interactionHost))
            var current: UIView? = hit
            while let view = current {
                let recognizers = view.gestureRecognizers ?? []
                NSLog("GESTURE197 path %@ recognizers %@", String(describing: type(of: view)),
                      String(describing: recognizers.map { type(of: $0) }))
                if let reference = view as? UITextView {
                    for gesture in recognizers { gesture.addTarget(self, action: #selector(trace(_:))) }
                    for item in reference.interactions {
                        if let native = item as? UITextInteraction {
                            NSLog("GESTURE197 native input %@ interaction %@", String(native.textInput === reference),
                                  String(native.view === reference))
                            inspect(native.gesturesForFailureRequirements)
                        }
                    }
                    inspect(recognizers)
                }
                if view === interactionHost { break }
                current = view.superview
            }
            inspect(interaction.gesturesForFailureRequirements)
            return hit
        }

        private func inspect(_ recognizers: [UIGestureRecognizer]) {
            let pan = panGestureRecognizer
            for gesture in recognizers {
                let before = gesture.delegate?.gestureRecognizer?(gesture, shouldBeRequiredToFailBy: pan) ?? false
                let after = gesture.delegate?.gestureRecognizer?(gesture, shouldRequireFailureOf: pan) ?? false
                let panBefore = pan.delegate?.gestureRecognizer?(pan, shouldBeRequiredToFailBy: gesture) ?? false
                let panAfter = pan.delegate?.gestureRecognizer?(pan, shouldRequireFailureOf: gesture) ?? false
                NSLog("GESTURE197 relationship %@ owner %@ enabled %@ long %@ pan %@/%@ gesture %@/%@",
                      String(describing: type(of: gesture)), String(describing: gesture.view.map { type(of: $0) }),
                      String(gesture.isEnabled), String(gesture is UILongPressGestureRecognizer),
                      String(panBefore), String(panAfter), String(before), String(after))
                NSLog("GESTURE197 description %@", gesture.debugDescription)
            }
        }

        @objc private func trace(_ gesture: UIGestureRecognizer) {
            guard gesture.state != .changed else { return }
            if let reference = gesture.view as? UITextView {
                NSLog("GESTURE197 native selection %@", NSStringFromRange(reference.selectedRange))
            }
            NSLog("GESTURE197 recognizer %@ state %ld", String(describing: type(of: gesture)), gesture.state.rawValue)
        }

        var code: DiffSelectableText? {
            if cachedText == nil, let diff {
                NSLog("GESTURE197 index built")
                let visible = diff.rows.files.indices.filter { diff.tableView(self, numberOfRowsInSection: $0) > 0 }
                cachedText = DiffSelectableText(document: diff.document, rows: diff.rows, visibleSections: visible)
            }
            return cachedText
        }

        func resetSelection(rowsChanged: Bool = true) {
            if isFirstResponder {
                // apple-lint: allow raw-keyboard-dismissal: The read-only selection must relinquish focus before its rows change.
                _ = resignFirstResponder()
            }
            selection = nil
            keyboardAnchor = nil
            if rowsChanged {
                cachedText = nil
            }
            for case let cell as DiffLineCell in visibleCells {
                cell.selectionGeometry = nil
            }
        }

        func interactionShouldBegin(_: UITextInteraction, at location: CGPoint) -> Bool {
            let point = convert(location, from: interactionHost)
            NSLog("GESTURE197 should begin %@, origin %@", NSCoder.string(for: point), NSCoder.string(for: bounds.origin))
            guard let diff, diff.composing == nil, let path = indexPathForRow(at: point),
                  let cell = cellForRow(at: path) as? DiffLineCell,
                  cell.label.convert(cell.label.bounds, to: self).contains(point),
                  let line = diff.row(at: path).codeLine
            else {
                return false
            }
            let kind = diff.document.lines[line].kind
            NSLog("GESTURE197 code hit %ld", line)
            return kind == .added || kind == .removed || kind == .context
        }

        func interactionWillBegin(_: UITextInteraction) {
            let focused = becomeFirstResponder()
            NSLog("GESTURE197 will begin focus %ld", focused ? 1 : 0)
        }

        override var canBecomeFirstResponder: Bool {
            true
        }

        override var keyCommands: [UIKeyCommand]? {
            guard selection != nil else { return nil }
            return [UIKeyCommand.inputLeftArrow, UIKeyCommand.inputRightArrow,
                    UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow].map {
                let command = UIKeyCommand(input: $0, modifierFlags: .shift, action: #selector(extend(_:)))
                command.wantsPriorityOverSystemBehavior = true
                return command
            }
        }

        @objc private func extend(_ command: UIKeyCommand) {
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

        // apple-lint: allow raw-keyboard-dismissal: UIKit calls this when focus leaves the noneditable diff.
        override func resignFirstResponder() -> Bool {
            // apple-lint: allow raw-keyboard-dismissal: UIKit decides whether the table can give up focus.
            guard super.resignFirstResponder() else { return false }
            selection = nil
            keyboardAnchor = nil
            return true
        }

        override func canPerformAction(_ action: Selector, withSender _: Any?) -> Bool {
            if action == #selector(extend(_:)) {
                return selection != nil
            }
            if action == #selector(copy(_:)) {
                return selection?.isEmpty == false
            }
            return action == #selector(selectAll(_:)) && isFirstResponder
        }

        override func copy(_: Any?) {
            guard let selection, !selection.isEmpty, let text = text(in: selection) else { return }
            UIPasteboard.general.string = text
        }

        override func selectAll(_: Any?) {
            setSelection(0 ..< length)
        }

        private func setSelection(_ bounds: Range<Int>) {
            inputDelegate?.selectionWillChange(self)
            selectedTextRange = DiffTextRange(bounds)
            inputDelegate?.selectionDidChange(self)
        }

        var selectedTextRange: UITextRange? {
            get { selection }
            set {
                selection = newValue as? DiffTextRange
                NSLog("GESTURE197 selected %@ focus %ld", String(describing: selection?.bounds), isFirstResponder ? 1 : 0)
                keyboardAnchor = nil
            }
        }

        weak var inputDelegate: (any UITextInputDelegate)?
        lazy var tokenizer: any UITextInputTokenizer = UITextInputStringTokenizer(textInput: self)
        var textInputView: UIView {
            self
        }

        var selectionAffinity: UITextStorageDirection = .forward
        var hasText: Bool {
            length > 0
        }

        var markedTextRange: UITextRange? {
            nil
        }

        var markedTextStyle: [NSAttributedString.Key: Any]?
        private var length: Int {
            code?.string.length ?? 0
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
