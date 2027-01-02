#if os(macOS)
    import AppKit
    import PRKitCore
    import PRKitDesign
    import SwiftUI

    /// A thread, a draft or the comment box. SwiftUI says when its height changes, and the list moves the rows under it.
    final class HostedRow: NSHostingView<AnyView> {
        var onResize: () -> Void = {}
        var height: CGFloat = 0

        override func invalidateIntrinsicContentSize() {
            super.invalidateIntrinsicContentSize()
            DispatchQueue.main.async { [weak self] in self?.onResize() }
        }

        /// Its height at `width`, the window's less the margins.
        func measure(width: CGFloat) -> CGFloat {
            setFrameSize(NSSize(width: width, height: frame.height))
            return ceil(fittingSize.height)
        }
    }

    @Observable final class HostedWidth {
        var value: CGFloat = 320
    }

    /// Lays a hosted row out to the window's width, which changes as the window does.
    struct HostedFrame<Content: View>: View {
        let width: HostedWidth
        let content: Content

        var body: some View {
            content
                .frame(width: width.value)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    final class HostedCell: NSView, PinnedToWindow {
        let host: HostedRow

        init(host: HostedRow) {
            self.host = host
            super.init(frame: .zero)
            host.removeFromSuperview()
            addSubview(host)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("not used from a storyboard")
        }

        func pin(offsetX: CGFloat, width: CGFloat) {
            let inset = DiffStyle.threadInset
            host.frame = NSRect(x: offsetX + inset, y: inset, width: width - inset * 2, height: host.height)
        }
    }

    final class DiffLineView: NSTableCellView {
        static let identifier = NSUserInterfaceItemIdentifier("line")
        let label = NSTextField(labelWithString: "")
        let sign = NSTextField(labelWithString: "")
        let oldNumber = NSTextField(labelWithString: "")
        let newNumber = NSTextField(labelWithString: "")
        /// A key line's number cell, behind its numbers (DESIGN.md, A key line): a layer of its own, its colour set
        /// again whenever the appearance changes. Drawn with `dirtyRect.fill()` it filled the whole row.
        private final class KeyCell: NSView {
            override init(frame: NSRect) {
                super.init(frame: frame)
                wantsLayer = true
            }

            @available(*, unavailable)
            required init?(coder _: NSCoder) {
                fatalError("not used from a storyboard")
            }

            override var wantsUpdateLayer: Bool {
                true
            }

            /// The key line's mark down the cell's leading edge, where the note's bar runs on from it.
            private let edge = CALayer()

            override func updateLayer() {
                layer?.backgroundColor = DiffStyle.keyLineCell.cgColor
                edge.backgroundColor = DiffStyle.keyLineMark.cgColor
                if edge.superlayer == nil {
                    layer?.addSublayer(edge)
                }
                placeEdge()
            }

            override func layout() {
                super.layout()
                placeEdge()
            }

            private func placeEdge() {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                edge.frame = CGRect(x: 0, y: 0, width: DiffStyle.keyLineEdgeWidth, height: bounds.height)
                CATransaction.commit()
            }
        }

        private let keyCell = KeyCell()
        // Use the same attributed text and wrapping as the label for AppKit's insertion and word boundaries.
        // Create the text system only for the endpoints a reader actually hits.
        private var code = NSAttributedString()
        var indent = 0

        private var layoutView: NSTextView?
        private var clipped = false

        private func layoutForSelection() -> NSTextView {
            if let layoutView, layoutView.frame.size == label.bounds.size {
                return layoutView
            }
            let view = layoutView ?? NSTextView(frame: label.bounds)
            view.frame = label.bounds
            view.textContainerInset = .zero
            view.textContainer?.containerSize = label.bounds.size
            view.textContainer?.lineFragmentPadding = 2
            view.textContainer?.maximumNumberOfLines = label.maximumNumberOfLines
            view.textContainer?.lineBreakMode = label.lineBreakMode
            view.textStorage?.setAttributedString(code)
            layoutView = view
            return view
        }

        func offsets(at point: NSPoint, clicks: Int) -> Range<Int> {
            let view = layoutForSelection()
            guard let layout = view.layoutManager, let container = view.textContainer else {
                return indent ..< indent
            }
            layout.ensureLayout(for: container)
            // A word is under the pointer, even on the right half of its last glyph. A caret rounds to the next gap.
            let character = layout.characterIndex(for: point, in: container, fractionOfDistanceBetweenInsertionPoints: nil)
            if clicks == 1 {
                let index = point.x <= container.lineFragmentPadding ? character : view.characterIndexForInsertion(at: point)
                if clipped, index >= code.length {
                    return Int.max ..< Int.max
                }
                let offset = index == 0 && point.x <= container.lineFragmentPadding ? 0 : min(index, code.length) + indent
                return offset ..< offset
            }
            let proposed = NSRange(location: min(character, code.length), length: 0)
            let selected = view.selectionRange(forProposedRange: proposed, granularity: .selectByWord)
            guard selected.location != NSNotFound else {
                return indent ..< indent
            }
            return (selected.location + indent) ..< (NSMaxRange(selected) + indent)
        }

        func highlight(_ selection: DiffSelection?, row: Int, active: Bool) {
            let range = selection?.characters(in: row, length: code.length + indent)
            guard let range, NSMaxRange(range) > indent, range.length > 0 else {
                label.attributedStringValue = code
                return
            }
            let start = max(0, range.location - indent)
            let selected = NSRange(location: start, length: NSMaxRange(range) - indent - start)
            let painted = NSMutableAttributedString(attributedString: code)
            let background = active ? NSColor.selectedTextBackgroundColor : NSColor.unemphasizedSelectedTextBackgroundColor
            let foreground = active ? NSColor.selectedTextColor : NSColor.unemphasizedSelectedTextColor
            painted.addAttribute(.backgroundColor, value: background, range: selected)
            painted.addAttribute(.foregroundColor, value: foreground, range: selected)
            label.attributedStringValue = painted
        }

        private var numberWidth: CGFloat = 0
        private var signWidth: CGFloat = 0
        private var lineNumbers: DiffLineNumbers = .standard
        /// The first row's height where the code wraps over several: the numbers and sign sit beside that row. Nil on one row.
        private var firstRowHeight: CGFloat?

        /// A label that wraps as a wrapped row's does: the list measures with one of these.
        static func wrappingLabel() -> NSTextField {
            let label = NSTextField(labelWithString: "")
            wrap(label, true)
            return label
        }

        private static func wrap(_ label: NSTextField, _ wraps: Bool) {
            label.usesSingleLineMode = !wraps
            label.maximumNumberOfLines = wraps ? 0 : 1
            label.lineBreakMode = wraps ? .byWordWrapping : .byClipping
            label.cell?.wraps = wraps
            label.cell?.isScrollable = false
            label.cell?.truncatesLastVisibleLine = false
        }

        override init(frame: NSRect) {
            super.init(frame: frame)
            identifier = Self.identifier
            label.lineBreakMode = .byClipping
            label.cell?.truncatesLastVisibleLine = false
            sign.alignment = .center
            sign.lineBreakMode = .byClipping
            keyCell.isHidden = true
            addSubview(keyCell)
            for number in [oldNumber, newNumber] {
                number.alignment = .right
                number.textColor = .secondaryLabelColor
                number.lineBreakMode = .byClipping
                addSubview(number)
            }
            addSubview(sign)
            addSubview(label)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("not used from a storyboard")
        }

        func configure(line: DiffDocument.Line, text: String, metrics: DiffMetrics, digits: Int, clipped: Bool = false) {
            Self.wrap(label, false)
            layoutView = nil
            self.clipped = clipped
            firstRowHeight = nil
            for field in [label, sign, oldNumber, newNumber] {
                field.font = metrics.code
            }
            indent = 0
            label.stringValue = text
            code = label.attributedStringValue
            setGutter(line, showSign: true, metrics: metrics, digits: digits)
        }

        /// A piece of a line wrapped in the row's width, as `DiffWrap.text` made it. Only a line's first piece has its
        /// numbers and sign. `rows` is how many of its rows are drawn, for a line shown cut; 0 is all of them.
        func configure(
            line: DiffDocument.Line, wrapped text: NSAttributedString, isFirstPiece: Bool, rows: Int = 0,
            metrics: DiffMetrics, digits: Int
        ) {
            Self.wrap(label, true)
            layoutView = nil
            clipped = false
            label.maximumNumberOfLines = rows
            firstRowHeight = metrics.rowHeight
            for field in [label, sign, oldNumber, newNumber] {
                field.font = metrics.code
            }
            label.lineBreakMode = DiffWrap.lineBreakMode(of: text)
            label.attributedStringValue = text
            code = text
            setGutter(isFirstPiece ? line : nil, showSign: isFirstPiece, metrics: metrics, digits: digits)
        }

        private func setGutter(_ line: DiffDocument.Line?, showSign: Bool, metrics: DiffMetrics, digits: Int) {
            let line = line ?? DiffDocument.Line(start: 0, length: 0, kind: .meta, file: 0, oldLine: 0, newLine: 0)
            lineNumbers = metrics.lineNumbers
            switch lineNumbers {
            case .off:
                oldNumber.stringValue = ""
                newNumber.stringValue = ""
                oldNumber.setAccessibilityLabel(nil)
                newNumber.setAccessibilityLabel(nil)
            case .compact:
                oldNumber.stringValue = ""
                oldNumber.setAccessibilityLabel(nil)
                if line.newLine > 0 {
                    newNumber.stringValue = String(line.newLine)
                    newNumber.setAccessibilityLabel("Line \(line.newLine)")
                } else if line.oldLine > 0 {
                    newNumber.stringValue = String(line.oldLine)
                    newNumber.setAccessibilityLabel("Old line \(line.oldLine)")
                } else {
                    newNumber.stringValue = ""
                    newNumber.setAccessibilityLabel(nil)
                }
            case .both:
                oldNumber.stringValue = line.oldLine > 0 ? String(line.oldLine) : ""
                newNumber.stringValue = line.newLine > 0 ? String(line.newLine) : ""
                oldNumber.setAccessibilityLabel(line.oldLine > 0 ? "Old line \(line.oldLine)" : nil)
                newNumber.setAccessibilityLabel(line.newLine > 0 ? "New line \(line.newLine)" : nil)
            }
            if showSign {
                switch line.kind {
                case .added: sign.stringValue = "+"
                case .removed: sign.stringValue = "-"
                case .context, .hunk, .file, .meta: sign.stringValue = ""
                }
                sign.textColor = DiffStyle.signColor(line.kind)
            } else {
                sign.stringValue = ""
            }
            numberWidth = metrics.lineNumberWidth(digits: digits)
            signWidth = metrics.signWidth
            needsLayout = true
        }

        /// Marks the row a key line's, or not: the tinted cell behind its numbers with the accent down its edge; the
        /// numbers turn ink and bold. After `configure`, which sets the numbers' font.
        func setKeyLine(_ isKeyLine: Bool) {
            keyCell.isHidden = !isKeyLine
            for number in [oldNumber, newNumber] {
                number.textColor = isKeyLine ? DiffStyle.keyLineNumber : .secondaryLabelColor
                if isKeyLine, let font = number.font {
                    number.font = DiffStyle.keyLineNumberFont(font)
                }
            }
            needsLayout = true
        }

        override func layout() {
            super.layout()
            let inset = DiffStyle.lineInset
            // Beside the first row of a wrapped line, which is the top one: AppKit counts up from the bottom.
            let numberHeight = min(firstRowHeight ?? bounds.height, bounds.height)
            let topY = bounds.height - numberHeight
            let signX: CGFloat
            switch lineNumbers {
            case .off:
                oldNumber.isHidden = true
                newNumber.isHidden = true
                oldNumber.frame = .zero
                newNumber.frame = .zero
                signX = inset
            case .compact:
                oldNumber.isHidden = true
                newNumber.isHidden = false
                oldNumber.frame = .zero
                newNumber.frame = NSRect(x: inset, y: topY, width: numberWidth, height: numberHeight)
                signX = inset + numberWidth + DiffStyle.lineNumberGap
            case .both:
                oldNumber.isHidden = false
                newNumber.isHidden = false
                oldNumber.frame = NSRect(x: inset, y: topY, width: numberWidth, height: numberHeight)
                newNumber.frame = NSRect(
                    x: inset + numberWidth + DiffStyle.lineNumberInnerGap, y: topY, width: numberWidth, height: numberHeight
                )
                signX = inset + numberWidth * 2 + DiffStyle.lineNumberInnerGap + DiffStyle.lineNumberGap
            }
            sign.frame = NSRect(x: signX, y: topY, width: signWidth, height: numberHeight)
            keyCell.frame = NSRect(x: 0, y: topY, width: DiffStyle.keyLineCellWidth(signX: signX), height: numberHeight)
            let codeX = signX + signWidth + DiffStyle.signGap
            label.frame = NSRect(x: codeX, y: 0, width: max(0, bounds.width - codeX - inset), height: bounds.height)
        }
    }

    /// "Show full line": a link the width of the code, under the pieces shown of a very long line. The list's click
    /// opens the line.
    final class DiffRestView: NSView {
        private let title: NSTextField
        private let codeX: CGFloat

        init(title text: String, metrics: DiffMetrics, digits: Int) {
            title = NSTextField(labelWithString: text)
            codeX = metrics.codeX(digits: digits)
            super.init(frame: .zero)
            title.font = metrics.code
            title.textColor = .controlAccentColor
            title.lineBreakMode = .byTruncatingMiddle
            title.setAccessibilityRole(.button)
            addSubview(title)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("not used from a storyboard")
        }

        override func layout() {
            super.layout()
            let height = title.fittingSize.height
            title.frame = NSRect(
                x: codeX, y: (bounds.height - height) / 2, width: max(0, bounds.width - codeX - DiffStyle.lineInset),
                height: height
            )
        }
    }

    /// A file's header: it sticks to the top while its file scrolls, a click folds it, and the circle marks it viewed.
    final class DiffFileHeaderView: NSView, PinnedToWindow {
        /// Resolve semantic colors under the view's current appearance. The table caches headers,
        /// so a solid layer fill avoids allocating a drawing surface for each file.
        private final class HeaderFill: NSView {
            private let color: NSColor

            init(_ color: NSColor) {
                self.color = color
                super.init(frame: .zero)
                wantsLayer = true
            }

            @available(*, unavailable)
            required init?(coder _: NSCoder) {
                fatalError("not used from a storyboard")
            }

            override var wantsUpdateLayer: Bool {
                true
            }

            override func updateLayer() {
                layer?.backgroundColor = color.cgColor
            }
        }

        private let bar = HeaderFill(.windowBackgroundColor)
        private let separator = HeaderFill(.separatorColor)
        private let chevron = NSImageView()
        private let path = NSTextField(labelWithString: "")
        private let rawPath: String
        private let change = NSTextField(labelWithString: "")
        private let viewed = NSButton()
        private var isViewed = false
        private let metrics: DiffMetrics
        /// The width the path's size was fitted to: fitted again only when it changes, not on every sideways scroll.
        private var fittedWidth: CGFloat?
        var onTap: () -> Void = {}
        var onViewed: (Bool) -> Void = { _ in }
        /// "Show whole file", on or off, from the header's right-click menu.
        var onWhole: (Bool) -> Void = { _ in }
        private let showsWhole: Bool?

        init(_ file: DiffRows.File, section: Int, isCollapsed: Bool, isViewed: Bool, metrics: DiffMetrics) {
            self.metrics = metrics
            rawPath = file.path
            showsWhole = file.showsWhole
            super.init(frame: .zero)
            menu = Self.menu(for: file, target: self)
            chevron.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: metrics.chevronSymbolSize, weight: .semibold))
            chevron.contentTintColor = .secondaryLabelColor
            path.font = metrics.headerPath
            path.lineBreakMode = .byTruncatingHead
            let regularFont = metrics.font.platformFont(points: metrics.headerPath.pointSize, isBold: false)
            path.attributedStringValue = DiffStyle.attributedHeaderPath(
                file.path, regularFont: regularFont, boldFont: metrics.headerPath
            )
            path.setAccessibilityIdentifier("file-header-\(section)")
            let text = NSMutableAttributedString(
                string: "+\(file.change.added)", attributes: [.foregroundColor: NSColor.systemGreen]
            )
            text.append(NSAttributedString(
                string: " −\(file.change.removed)", attributes: [.foregroundColor: NSColor.systemRed]
            ))
            text.addAttribute(
                .font, value: metrics.headerChange,
                range: NSRange(location: 0, length: text.length)
            )
            change.attributedStringValue = text
            change.alignment = .right
            viewed.isBordered = false
            viewed.target = self
            viewed.action = #selector(viewedClicked)
            viewed.setAccessibilityIdentifier("file-viewed-\(section)")
            for view in [chevron, path, change, viewed, separator] {
                bar.addSubview(view)
            }
            addSubview(bar)
            addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(clicked)))
            setViewed(isViewed)
            setCollapsed(isCollapsed)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("not used from a storyboard")
        }

        func setViewed(_ isViewed: Bool) {
            self.isViewed = isViewed
            viewed.image = NSImage(
                systemSymbolName: isViewed ? "checkmark.circle.fill" : "circle", accessibilityDescription: "Viewed"
            )?.withSymbolConfiguration(.init(pointSize: metrics.viewedSymbolSize, weight: .regular))
            viewed.contentTintColor = isViewed ? .systemGreen : .secondaryLabelColor
            viewed.setAccessibilityValue(isViewed ? "on" : "off")
        }

        func setCollapsed(_ isCollapsed: Bool) {
            path.setAccessibilityValue(isCollapsed ? "collapsed" : "open")
            let angle: CGFloat = isCollapsed ? 90 : 0
            guard chevron.frameCenterRotation != angle else {
                return
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.28
                chevron.animator().frameCenterRotation = angle
            }
        }

        func pin(offsetX: CGFloat, width: CGFloat) {
            let height = metrics.fileHeaderHeight
            bar.frame = NSRect(x: offsetX, y: 0, width: width, height: height)
            separator.frame = NSRect(x: 0, y: 0, width: width, height: PRStyle.hairline)
            let inset = Space.sm
            let chevronWidth = metrics.chevronSymbolSize + Space.xs
            let changeWidth = change.fittingSize.width
            let rotation = chevron.frameCenterRotation
            chevron.frameCenterRotation = 0
            chevron.frame = NSRect(x: inset, y: 0, width: chevronWidth, height: height)
            chevron.frameCenterRotation = rotation
            viewed.frame = NSRect(
                x: width - metrics.viewedTarget, y: 0, width: metrics.viewedTarget, height: height
            )
            let changeHeight = change.fittingSize.height
            change.frame = NSRect(
                x: viewed.frame.minX - changeWidth, y: (height - changeHeight) / 2, width: changeWidth, height: changeHeight
            )
            // Not from the chevron's frame: turned, its frame is the box around it, wider than it stands.
            let pathX = inset + chevronWidth + Space.sm
            let pathWidth = change.frame.minX - pathX - Space.sm
            if fittedWidth != pathWidth {
                fittedWidth = pathWidth
                path.attributedStringValue = metrics.attributedHeaderPath(fitting: rawPath, in: pathWidth)
            }
            let pathHeight = path.fittingSize.height
            path.frame = NSRect(x: pathX, y: (height - pathHeight) / 2, width: pathWidth, height: pathHeight)
        }

        @objc private func clicked() {
            onTap()
        }

        @objc private func viewedClicked() {
            onViewed(!isViewed)
        }

        /// A right click on the header: "Show whole file", ticked while every line of the file is shown. A file whose
        /// diff leaves nothing out has no menu.
        private static func menu(for file: DiffRows.File, target: DiffFileHeaderView) -> NSMenu? {
            guard let isOn = file.showsWhole else {
                return nil
            }
            let item = NSMenuItem(title: DiffRows.File.wholeTitle, action: #selector(wholeClicked), keyEquivalent: "")
            item.target = target
            item.state = isOn ? .on : .off
            item.identifier = NSUserInterfaceItemIdentifier(file.wholeIdentifier)
            item.setAccessibilityIdentifier(file.wholeIdentifier)
            let menu = NSMenu()
            menu.addItem(item)
            return menu
        }

        @objc private func wholeClicked() {
            if let showsWhole {
                onWhole(!showsWhole)
            }
        }
    }

    /// "Show 12 hidden lines", "Show N more lines" or "Show less": a button the width of the code, so a test and
    /// VoiceOver find it by its identifier, with the small spinner after its words while its file is read.
    final class DiffGapView: NSView {
        private let button: NSButton
        private let spinner = NSProgressIndicator()
        private let codeX: CGFloat
        var onPress: () -> Void = {}

        init(title: String, identifier: String, isBusy: Bool, metrics: DiffMetrics, digits: Int) {
            button = NSButton(title: title, target: nil, action: nil)
            codeX = metrics.codeX(digits: digits)
            super.init(frame: .zero)
            button.isBordered = false
            button.alignment = .left
            button.lineBreakMode = .byTruncatingMiddle
            button.attributedTitle = NSAttributedString(
                string: title, attributes: [.font: metrics.code, .foregroundColor: NSColor.controlAccentColor]
            )
            button.target = self
            button.action = #selector(pressed)
            button.setAccessibilityElement(true)
            button.setAccessibilityRole(.button)
            button.setAccessibilityIdentifier(identifier)
            button.setAccessibilityLabel(title)
            button.setAccessibilityValue(isBusy ? "Loading" : nil)
            addSubview(button)
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.isDisplayedWhenStopped = false
            addSubview(spinner)
            if isBusy {
                spinner.startAnimation(nil)
            }
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("not used from a storyboard")
        }

        override func layout() {
            super.layout()
            let size = button.fittingSize
            spinner.sizeToFit()
            let side = spinner.frame.width
            let width = min(size.width, max(0, bounds.width - codeX - DiffStyle.lineInset - side - Space.sm))
            button.frame = NSRect(x: codeX, y: (bounds.height - size.height) / 2, width: width, height: size.height)
            spinner.frame.origin = NSPoint(x: button.frame.maxX + Space.sm, y: (bounds.height - side) / 2)
        }

        @objc private func pressed() {
            onPress()
        }
    }

    extension DiffTableContainer {
        /// A line of code, or one piece of a long one where lines wrap: the line's numbers are beside its first.
        func lineView(_ index: Int, piece: Int = 0, row: Int? = nil) -> NSView {
            let reused = table.makeView(withIdentifier: DiffLineView.identifier, owner: nil) as? DiffLineView
            let view = reused ?? DiffLineView()
            let line = document.lines[index]
            if rows.wraps {
                // Before the list has a width a row is asked for by a test alone, and nothing is narrow enough to wrap.
                let wrap = wrap ?? DiffWrap(metrics: metrics, width: DiffWrap.unbounded)
                let text = wrap.text(line: index, piece: piece, of: document)
                view.configure(
                    line: line, wrapped: text, isFirstPiece: piece == 0,
                    rows: rows.cut.contains(index) ? DiffWrap.shownRows : 0, metrics: metrics,
                    digits: document.lineNumberDigits
                )
                view.indent = max(0, document.codeText(ofLine: index, piece: piece).utf16.count - text.length)
            } else {
                let text = document.codeText(of: line, limit: DiffDocument.columns)
                view.configure(
                    line: line, text: document.isClipped(line) ? "\(text)⋯" : text,
                    metrics: metrics, digits: document.lineNumberDigits, clipped: document.isClipped(line)
                )
            }
            if let row, let selection = table.selection {
                view.highlight(selection, row: row, active: table.hasFocus)
            }
            // The number cell sits beside the line's first piece, where its numbers are.
            view.setKeyLine(piece == 0 && rows.keyLines.contains(index))
            view.setAccessibilityValue(
                DiffLineNames.value(isKeyLine: rows.keyLines.contains(index), isSelected: index == rows.noteLine)
            )
            view.setAccessibilityIdentifier(DiffLineNames.identifier(line, index: index, piece: piece))
            return view
        }

        /// The row that offers a gap, "Show 12 hidden lines", on the hunk header's ground. `part` is "more" for
        /// "Show N more lines" and "less" for "Show less".
        func gapView(_ gap: DiffRows.Gap, part: String? = nil) -> NSView {
            let title = part == "more" ? gap.moreTitle : part == "less" ? DiffRows.Gap.lessTitle : gap.title
            let view = DiffGapView(
                title: title, identifier: gap.identifier(part), isBusy: part == nil && gap.state == .loading,
                metrics: metrics, digits: document.lineNumberDigits
            )
            view.onPress = { [weak self] in
                if part == "more" {
                    self?.actions.hidden.showAll(gap)
                } else {
                    self?.press(gap)
                }
            }
            return view
        }

        /// A failed gap's row is a card on the list's own ground.
        func gapFill(_ gap: DiffRows.Gap) -> NSColor {
            if case .failed = gap.state {
                return .clear
            }
            return DiffStyle.background(.hunk)
        }

        /// "Show full line", under the start of a very long line; "Show less" under its end.
        func restView(_ index: Int, isLess: Bool = false) -> NSView {
            let view = DiffRestView(
                title: isLess ? DiffWrap.lessTitle : DiffWrap.restTitle(document.lines[index]), metrics: metrics, digits: document.lineNumberDigits
            )
            view.setAccessibilityIdentifier("diff-line-\(index)-\(isLess ? "less" : "rest")")
            return view
        }

        func headerView(_ section: Int) -> NSView {
            if let header = headers[section] {
                header.pin(offsetX: contentView.bounds.minX, width: contentView.bounds.width)
                return header
            }
            let file = rows.files[section]
            let header = DiffFileHeaderView(
                file, section: section, isCollapsed: isCollapsed(section), isViewed: viewed.contains(file.path),
                metrics: metrics
            )
            headers[section] = header
            header.onTap = { [weak self] in self?.toggleFile(section) }
            header.onViewed = { [weak self] in self?.actions.setViewed($0, file.path) }
            header.onWhole = { [weak self] in self?.actions.hidden.setWholeFile($0, file.path) }
            header.pin(offsetX: contentView.bounds.minX, width: contentView.bounds.width)
            return header
        }

        func hostedID(section: Int, row: Int) -> String? {
            switch self.row(section: section, row: row) {
            case .line, .piece, .rest, .less, .gapMore, .gapLess: nil
            case let .gap(index): rows.gaps[index].failureID
            case let .thread(index): rows.threads[index].id
            case let .draft(index): rows.pending[index].id
            case .note: rows.note?.id
            }
        }

        /// The host for a thread, a draft or the box, kept by id and given its current content.
        func hostedRow(section: Int, row: Int) -> HostedRow? {
            switch self.row(section: section, row: row) {
            case .line, .piece, .rest, .less, .gapMore, .gapLess:
                return nil
            case let .gap(index):
                let gap = rows.gaps[index]
                guard case let .failed(words) = gap.state else {
                    return nil
                }
                return host(gap.failureID) {
                    DiffGapFailure(gap: gap, words: words) { [weak self] in self?.actions.hidden.retry(gap) }
                }
            case let .thread(index):
                let thread = rows.threads[index]
                let isCollapsed = thread.isResolved != actions.folds.isFlipped(thread.id)
                return host(thread.id) {
                    PRThreadCard(
                        thread: thread, isCollapsed: isCollapsed, replyText: actions.replyText(thread),
                        onToggle: { [weak self] in self?.toggleThread(thread.id) },
                        reply: { [weak self] text in try await self?.actions.reply(thread, text) },
                        setResolved: { [weak self] in try await self?.actions.setResolved(thread, $0) }
                    )
                }
            case let .draft(index):
                let comment = rows.pending[index]
                return host(comment.id) {
                    PRPendingCard(comment: comment, actions: actions.pending)
                }
            case .note:
                guard let note = rows.note else {
                    return nil
                }
                return host(note.id) {
                    PRKeyLineNote(item: note, actions: actions)
                        .keyLineEdge(inset: DiffStyle.threadInset)
                }
            }
        }

        private func host(_ id: String, @ViewBuilder content: () -> some View) -> HostedRow {
            let view = AnyView(HostedFrame(width: hostedWidth, content: content().environment(\.openURL, actions.openURL)))
            if let existing = hosted[id] {
                existing.rootView = view
                return existing
            }
            let host = HostedRow(rootView: view)
            host.sizingOptions = [.intrinsicContentSize]
            host.onResize = { [weak self] in self?.remeasure(id) }
            hosted[id] = host
            host.height = host.measure(width: hostedWidth.value)
            return host
        }

        /// A thread opened, a reply grew: the rows under it move.
        func remeasure(_ id: String) {
            guard let host = hosted[id] else {
                return
            }
            let height = host.measure(width: hostedWidth.value)
            guard height != host.height else {
                return
            }
            host.height = height
            let changed = IndexSet(items.indices.filter { row in
                guard case let .row(section, drawn) = items[row] else {
                    return false
                }
                return hostedID(section: section, row: drawn) == id
            })
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                table.noteHeightOfRows(withIndexesChanged: changed)
            }
            (host.superview as? HostedCell)?.pin(offsetX: contentView.bounds.minX, width: contentView.bounds.width)
        }

        func remeasureAll() {
            for host in hosted.values {
                host.height = host.measure(width: hostedWidth.value)
            }
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0 ..< table.numberOfRows))
        }
    }
#endif
