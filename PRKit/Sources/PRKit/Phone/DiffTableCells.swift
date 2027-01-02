#if os(iOS)
    import PRKitCore
    import PRKitDesign
    import SwiftUI
    import UIKit

    final class DiffLineCell: UITableViewCell {
        static let identifier = "line"
        let label = UILabel()
        let sign = UILabel()
        let oldNumber = UILabel()
        let newNumber = UILabel()
        /// A key line's number cell, behind its numbers (DESIGN.md, A key line).
        private let keyCell = UIView()
        /// The key line's mark down the cell's leading edge, where the note's bar runs on from it.
        private let keyEdge = UIView(frame: CGRect(x: 0, y: 0, width: DiffStyle.keyLineEdgeWidth, height: 0))
        private var numberWidth: CGFloat = 0
        private var signWidth: CGFloat = 0
        private var lineNumbers: DiffLineNumbers = .standard
        /// The first row's height where the code wraps over several: the numbers and sign sit beside that row. Nil on one row.
        private var firstRowHeight: CGFloat?

        /// A label that wraps as a wrapped row's does: the table measures with one of these.
        static func wrappingLabel() -> UILabel {
            let label = UILabel()
            label.numberOfLines = 0
            label.lineBreakMode = .byWordWrapping
            return label
        }

        override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
            super.init(style: style, reuseIdentifier: reuseIdentifier)
            selectionStyle = .none
            label.lineBreakMode = .byClipping
            sign.textAlignment = .center
            keyCell.backgroundColor = DiffStyle.keyLineCell
            keyEdge.backgroundColor = DiffStyle.keyLineMark
            keyEdge.autoresizingMask = .flexibleHeight
            keyCell.addSubview(keyEdge)
            keyCell.isHidden = true
            contentView.addSubview(keyCell)
            for number in [oldNumber, newNumber] {
                number.textAlignment = .right
                number.textColor = .secondaryLabel
                contentView.addSubview(number)
            }
            contentView.addSubview(sign)
            contentView.addSubview(label)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("not used from a storyboard")
        }

        func configure(line: DiffDocument.Line, text: String, metrics: DiffMetrics, digits: Int) {
            label.attributedText = nil
            label.numberOfLines = 1
            label.lineBreakMode = .byClipping
            firstRowHeight = nil
            for field in [label, sign, oldNumber, newNumber] {
                field.font = metrics.code
            }
            label.text = text
            setGutter(line, showSign: true, metrics: metrics, digits: digits)
        }

        /// A piece of a line wrapped in the row's width, as `DiffWrap.text` made it. Only a line's first piece has its
        /// numbers and diff sign. `rows` is how many of its rows are drawn, for a line shown cut; 0 is all of them.
        func configure(
            line: DiffDocument.Line, wrapped text: NSAttributedString, isFirstPiece: Bool, rows: Int = 0,
            metrics: DiffMetrics, digits: Int
        ) {
            label.numberOfLines = rows
            label.font = metrics.code
            label.attributedText = text
            label.lineBreakMode = DiffWrap.lineBreakMode(of: text)
            firstRowHeight = metrics.rowHeight
            for field in [sign, oldNumber, newNumber] {
                field.font = metrics.code
            }
            setGutter(isFirstPiece ? line : nil, showSign: isFirstPiece, metrics: metrics, digits: digits)
        }

        private func setGutter(_ line: DiffDocument.Line?, showSign: Bool, metrics: DiffMetrics, digits: Int) {
            let line = line ?? DiffDocument.Line(start: 0, length: 0, kind: .meta, file: 0, oldLine: 0, newLine: 0)
            lineNumbers = metrics.lineNumbers
            switch lineNumbers {
            case .off:
                oldNumber.text = ""
                newNumber.text = ""
                oldNumber.accessibilityLabel = nil
                newNumber.accessibilityLabel = nil
            case .compact:
                oldNumber.text = ""
                oldNumber.accessibilityLabel = nil
                if line.newLine > 0 {
                    newNumber.text = String(line.newLine)
                    newNumber.accessibilityLabel = "Line \(line.newLine)"
                } else if line.oldLine > 0 {
                    newNumber.text = String(line.oldLine)
                    newNumber.accessibilityLabel = "Old line \(line.oldLine)"
                } else {
                    newNumber.text = ""
                    newNumber.accessibilityLabel = nil
                }
            case .both:
                oldNumber.text = line.oldLine > 0 ? String(line.oldLine) : ""
                newNumber.text = line.newLine > 0 ? String(line.newLine) : ""
                oldNumber.accessibilityLabel = line.oldLine > 0 ? "Old line \(line.oldLine)" : nil
                newNumber.accessibilityLabel = line.newLine > 0 ? "New line \(line.newLine)" : nil
            }
            if showSign {
                switch line.kind {
                case .added: sign.text = "+"
                case .removed: sign.text = "-"
                case .context, .hunk, .file, .meta: sign.text = ""
                }
                sign.textColor = DiffStyle.signColor(line.kind)
            } else {
                sign.text = ""
            }
            numberWidth = metrics.lineNumberWidth(digits: digits)
            signWidth = metrics.signWidth
            setNeedsLayout()
        }

        /// Marks the row a key line's, or not: the tinted cell behind its numbers with the accent down its edge; the
        /// numbers turn ink and bold. After `configure`, which sets the numbers' font.
        func setKeyLine(_ isKeyLine: Bool) {
            keyCell.isHidden = !isKeyLine
            for number in [oldNumber, newNumber] {
                number.textColor = isKeyLine ? DiffStyle.keyLineNumber : .secondaryLabel
                if isKeyLine, let font = number.font {
                    number.font = DiffStyle.keyLineNumberFont(font)
                }
            }
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let inset = DiffStyle.lineInset
            let numberHeight = min(firstRowHeight ?? .greatestFiniteMagnitude, contentView.bounds.height)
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
                newNumber.frame = CGRect(x: inset, y: 0, width: numberWidth, height: numberHeight)
                signX = inset + numberWidth + DiffStyle.lineNumberGap
            case .both:
                oldNumber.isHidden = false
                newNumber.isHidden = false
                oldNumber.frame = CGRect(x: inset, y: 0, width: numberWidth, height: numberHeight)
                newNumber.frame = CGRect(
                    x: inset + numberWidth + DiffStyle.lineNumberInnerGap, y: 0, width: numberWidth, height: numberHeight
                )
                signX = inset + numberWidth * 2 + DiffStyle.lineNumberInnerGap + DiffStyle.lineNumberGap
            }
            sign.frame = CGRect(x: signX, y: 0, width: signWidth, height: numberHeight)
            keyCell.frame = CGRect(x: 0, y: 0, width: DiffStyle.keyLineCellWidth(signX: signX), height: numberHeight)
            let codeX = signX + signWidth + DiffStyle.signGap
            label.frame = CGRect(x: codeX, y: 0, width: max(0, contentView.bounds.width - codeX - inset), height: contentView.bounds.height)
        }
    }

    /// "Show full line": a button the width of the code, under the pieces shown of a very long line.
    final class DiffRestCell: UITableViewCell {
        static let identifier = "rest"
        private let title = UILabel()
        /// Turns while the row's file is being read.
        private let spinner = UIActivityIndicatorView(style: .medium)
        private var codeX: CGFloat = 0

        override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
            super.init(style: style, reuseIdentifier: reuseIdentifier)
            selectionStyle = .none
            title.textColor = .tintColor
            title.adjustsFontSizeToFitWidth = true
            contentView.addSubview(title)
            spinner.hidesWhenStopped = true
            contentView.addSubview(spinner)
            isAccessibilityElement = true
            accessibilityTraits = .button
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("not used from a storyboard")
        }

        func configure(title text: String, metrics: DiffMetrics, digits: Int, isBusy: Bool = false) {
            title.font = metrics.code
            title.text = text
            accessibilityLabel = text
            codeX = metrics.codeX(digits: digits)
            if isBusy {
                spinner.startAnimating()
            } else {
                spinner.stopAnimating()
            }
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let bounds = contentView.bounds
            let room = max(0, bounds.width - codeX - DiffStyle.lineInset)
            guard spinner.isAnimating else {
                title.frame = CGRect(x: codeX, y: 0, width: room, height: bounds.height)
                return
            }
            // The words keep their place and the spinner turns after them.
            let side = spinner.intrinsicContentSize.width
            let width = min(ceil(title.sizeThatFits(bounds.size).width), max(0, room - side - Space.sm))
            title.frame = CGRect(x: codeX, y: 0, width: width, height: bounds.height)
            spinner.center = CGPoint(x: title.frame.maxX + Space.sm + side / 2, y: bounds.midY)
        }
    }

    /// A file's header: it sticks to the top while its file scrolls, and a tap folds the file. The table is wider than the
    /// screen, so `bar` is held to the visible width and moved back as the table scrolls sideways. A path too long for
    /// its room scrolls sideways in it, opening on the file's name at its end (Jai's feedback, build 305).
    final class DiffFileHeader: UITableViewHeaderFooterView, UIScrollViewDelegate {
        static let identifier = "file"
        private static let fadeWidth: CGFloat = 18
        private let bar = UIView()
        /// The header's fill above it, up through the status bar, while it is pinned with the bars gone (jai/prhub#212).
        private let reach = UIView()
        private var reachHeight: CGFloat = 0
        private let separator = UIView()
        private let chevron = UIImageView(image: UIImage(systemName: "chevron.down"))
        /// The path's room: the header's button for accessibility, holding the scroll the path moves in. A scroll view
        /// is always a scroll view to XCUITest and VoiceOver, never a button, and a scrolled label's frame runs off the
        /// screen.
        private let pathRoom = UIView()
        private let pathScroll = UIScrollView()
        private let path = UILabel()
        private let pathFade = CAGradientLayer()
        private let change = UILabel()
        private let viewed = UIButton(type: .system)
        private var isViewed = false
        private var metrics: DiffMetrics?
        /// The width the path's size was fitted to: fitted again only when it changes, not on every sideways scroll.
        private var fittedWidth: CGFloat?
        var onTap: () -> Void = {}
        var onViewed: (Bool) -> Void = { _ in }
        /// "Show whole file", on or off, from the header's menu.
        var onWhole: (Bool) -> Void = { _ in }
        /// The file as configured: its menu reads how "Show whole file" stands when it opens.
        private var file: DiffRows.File?

        override init(reuseIdentifier: String?) {
            super.init(reuseIdentifier: reuseIdentifier)
            contentView.backgroundColor = .clear
            bar.backgroundColor = DiffStyle.fileHeaderBackground
            reach.backgroundColor = DiffStyle.fileHeaderBackground
            reach.isHidden = true
            separator.backgroundColor = .separator
            chevron.tintColor = .secondaryLabel
            // Drawn at its symbol size, never scaled to its box: turned, the box would hand it the row's height.
            chevron.contentMode = .center
            path.lineBreakMode = .byClipping
            pathScroll.showsHorizontalScrollIndicator = false
            pathScroll.showsVerticalScrollIndicator = false
            pathScroll.alwaysBounceVertical = false
            pathScroll.scrollsToTop = false
            pathScroll.delegate = self
            pathScroll.addSubview(path)
            pathRoom.addSubview(pathScroll)
            change.textAlignment = .right
            viewed.addTarget(self, action: #selector(viewedTapped), for: .touchUpInside)
            for view in [chevron, pathRoom, change, viewed, separator] {
                bar.addSubview(view)
            }
            contentView.addSubview(reach)
            contentView.addSubview(bar)
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
            addInteraction(UIContextMenuInteraction(delegate: self))
            pathRoom.isAccessibilityElement = true
            pathRoom.accessibilityTraits = .button
            accessibilityElements = [pathRoom, viewed]
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("not used from a storyboard")
        }

        func configure(
            _ file: DiffRows.File, section: Int, isCollapsed: Bool, isViewed: Bool, metrics: DiffMetrics
        ) {
            self.metrics = metrics
            self.file = file
            // VoiceOver's way to the menu's one item.
            pathRoom.accessibilityCustomActions = file.showsWhole.map { isOn in
                [UIAccessibilityCustomAction(name: DiffRows.File.wholeTitle) { [weak self] _ in
                    self?.onWhole(!isOn)
                    return true
                }]
            }
            chevron.preferredSymbolConfiguration = .init(pointSize: metrics.chevronSymbolSize, weight: .semibold)
            path.font = metrics.headerPath
            change.font = metrics.headerChange
            let regularFont = metrics.font.platformFont(points: metrics.headerPath.pointSize, isBold: false)
            path.attributedText = DiffStyle.attributedHeaderPath(
                file.path, regularFont: regularFont, boldFont: metrics.headerPath
            )
            fittedWidth = nil
            let text = NSMutableAttributedString(
                string: "+\(file.change.added)", attributes: [.foregroundColor: UIColor.systemGreen]
            )
            text.append(NSAttributedString(
                string: " −\(file.change.removed)", attributes: [.foregroundColor: UIColor.systemRed]
            ))
            change.attributedText = text
            pathRoom.accessibilityLabel = file.path
            pathRoom.accessibilityIdentifier = "file-header-\(section)"
            viewed.accessibilityIdentifier = "file-viewed-\(section)"
            setViewed(isViewed)
            setCollapsed(isCollapsed, animated: false)
        }

        func setViewed(_ isViewed: Bool) {
            self.isViewed = isViewed
            let symbol = UIImage(
                systemName: isViewed ? "checkmark.circle.fill" : "circle",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: metrics?.viewedSymbolSize ?? 0, weight: .regular)
            )
            viewed.setImage(symbol, for: .normal)
            viewed.tintColor = isViewed ? .systemGreen : .secondaryLabel
            viewed.accessibilityLabel = "Viewed"
            viewed.accessibilityValue = isViewed ? "on" : "off"
        }

        func setCollapsed(_ isCollapsed: Bool, animated: Bool) {
            pathRoom.accessibilityValue = isCollapsed ? "collapsed" : "open"
            let turn = { self.chevron.transform = CGAffineTransform(rotationAngle: isCollapsed ? -.pi / 2 : 0) }
            if animated {
                UIView.animate(withDuration: 0.28, animations: turn)
            } else {
                turn()
            }
        }

        /// Where the screen is, in the table's sideways scroll. The viewed mark's tap target is a square the row's height
        /// at the right edge, the same viewed or not, so marking a file never moves the path or the counts.
        func pin(toVisibleWidth width: CGFloat, offsetX: CGFloat) {
            guard let metrics else {
                return
            }
            let height = metrics.fileHeaderHeight
            bar.frame = CGRect(x: offsetX, y: 0, width: width, height: height)
            separator.frame = CGRect(x: 0, y: height - PRStyle.hairline, width: width, height: PRStyle.hairline)
            change.sizeToFit()
            let changeWidth = change.bounds.width
            // Bounds and center, not frame: the chevron is turned when folded, and a turned view's frame is undefined.
            let chevronWidth = metrics.chevronSymbolSize + Space.xs
            chevron.bounds = CGRect(x: 0, y: 0, width: chevronWidth, height: height)
            chevron.center = CGPoint(x: Space.xs + chevronWidth / 2, y: height / 2)
            viewed.frame = CGRect(x: width - metrics.viewedTarget, y: 0, width: metrics.viewedTarget, height: height)
            change.frame = CGRect(x: viewed.frame.minX - changeWidth, y: 0, width: changeWidth, height: height)
            let pathX = Space.xs + chevronWidth + Space.xs
            let room = max(0, change.frame.minX - pathX - Space.sm)
            pathRoom.frame = CGRect(x: pathX, y: 0, width: room, height: height)
            pathScroll.frame = pathRoom.bounds
            if fittedWidth != room {
                fittedWidth = room
                let rawPath = file?.path ?? path.text ?? ""
                path.attributedText = metrics.attributedHeaderPath(fitting: rawPath, in: room)
                let width = max(room, ceil(path.sizeThatFits(CGSize(width: .greatestFiniteMagnitude, height: height)).width))
                path.frame = CGRect(x: 0, y: 0, width: width, height: height)
                pathScroll.contentSize = path.frame.size
                pathScroll.contentOffset = CGPoint(x: width - room, y: 0)
            }
            updatePathFade()
            layoutReach()
        }

        /// How far the header's fill reaches above it: the top inset while it is the pinned one with the bars gone, else
        /// nothing. The same view as the header under the same system effects, so the two can't differ.
        func setReach(_ height: CGFloat) {
            guard height != reachHeight else {
                return
            }
            reachHeight = height
            UIView.performWithoutAnimation { layoutReach() }
        }

        private func layoutReach() {
            reach.isHidden = reachHeight <= 0
            reach.frame = CGRect(x: bar.frame.minX, y: -reachHeight, width: bar.frame.width, height: reachHeight)
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            if scrollView === pathScroll {
                updatePathFade()
            }
        }

        /// Softens the scrolled edge of a long path so characters fade instead of hard-clipping mid-glyph.
        private func updatePathFade() {
            let room = pathRoom.bounds.width
            let content = pathScroll.contentSize.width
            guard room > 0, content > room + 0.5 else {
                pathRoom.layer.mask = nil
                return
            }
            let fadesLeading = pathScroll.contentOffset.x > 1
            let fadesTrailing = pathScroll.contentOffset.x + room < content - 1
            guard fadesLeading || fadesTrailing else {
                pathRoom.layer.mask = nil
                return
            }
            let stop = min(0.25, Double(Self.fadeWidth / room))
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            pathFade.frame = pathRoom.bounds
            pathFade.startPoint = CGPoint(x: 0, y: 0.5)
            pathFade.endPoint = CGPoint(x: 1, y: 0.5)
            let clear = UIColor.clear.cgColor
            let solid = UIColor.black.cgColor
            pathFade.colors = [fadesLeading ? clear : solid, solid, solid, fadesTrailing ? clear : solid]
            pathFade.locations = [0, NSNumber(value: stop), NSNumber(value: 1 - stop), 1]
            pathRoom.layer.mask = pathFade
            CATransaction.commit()
        }

        /// The reach covers code lines behind the clock: a touch there lands on the header, not on a line nobody sees.
        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            super.point(inside: point, with: event) || isBehindTheClock(point)
        }

        /// A touch on the reach, above the header: it does nothing, because the header folds and opens its menu only
        /// from itself.
        func isBehindTheClock(_ point: CGPoint) -> Bool {
            !reach.isHidden && reach.frame.contains(point)
        }

        @objc private func tapped(_ tap: UITapGestureRecognizer) {
            guard !isBehindTheClock(tap.location(in: self)) else {
                return
            }
            onTap()
        }

        @objc private func viewedTapped() {
            onViewed(!isViewed)
        }
    }

    /// A long press on a file's header: "Show whole file", ticked while every line of the file is shown. A file whose
    /// diff leaves nothing out has no menu.
    extension DiffFileHeader: UIContextMenuInteractionDelegate {
        func contextMenuInteraction(
            _: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
        ) -> UIContextMenuConfiguration? {
            guard !isBehindTheClock(location), let file, let isOn = file.showsWhole else {
                return nil
            }
            return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
                let action = UIAction(title: DiffRows.File.wholeTitle, state: isOn ? .on : .off) { _ in
                    self?.onWhole(!isOn)
                }
                action.accessibilityIdentifier = file.wholeIdentifier
                return UIMenu(children: [action])
            })
        }

        /// The bar on screen is what lifts: with wrapping off the header itself is as wide as the code.
        func contextMenuInteraction(
            _: UIContextMenuInteraction, configuration _: UIContextMenuConfiguration,
            highlightPreviewForItemWithIdentifier _: any NSCopying
        ) -> UITargetedPreview? {
            UITargetedPreview(view: bar)
        }
    }

    /// A row SwiftUI draws (a thread, a draft, a key line's note), moved by the table's sideways scroll so it stays on
    /// screen. Kept here, not only set from outside: the cell lays its content view out again on its own, and a frame set
    /// under a transform is undefined, so the move comes off for the layout and goes back after it.
    final class DiffHostedCell: UITableViewCell {
        var offsetX: CGFloat = 0 {
            didSet {
                if offsetX != oldValue {
                    setNeedsLayout()
                }
            }
        }

        override func layoutSubviews() {
            contentView.transform = .identity
            super.layoutSubviews()
            contentView.transform = CGAffineTransform(translationX: offsetX, y: 0)
        }
    }

    final class ReportingTableView: UITableView {
        var onContent: (() -> Void)?
        /// A fold or a reload changed how tall the diff is.
        var onContentSize: (() -> Void)?

        override var contentSize: CGSize {
            didSet {
                if contentSize.height != oldValue.height {
                    onContentSize?()
                }
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if !visibleCells.isEmpty {
                onContent?()
                onContent = nil
            }
        }
    }

    struct DiffTableView: UIViewRepresentable {
        let document: DiffDocument
        let rows: DiffRows
        let viewed: Set<String>
        let jump: DiffJump?
        let composing: Int?
        let topInset: CGFloat
        var bottomInset: CGFloat = 0
        var headerReachesTop = false
        /// The key lines strip, pinned above the file header (`DiffTableContainer.update(strip:)`).
        var strip: AnyView?
        let font: DiffFont
        var lineNumbers: DiffLineNumbers = .standard
        let onContent: () -> Void
        let actions: DiffActions

        func makeUIView(context _: Context) -> DiffTableContainer {
            let container = DiffTableContainer(
                document: document, rows: rows, viewed: viewed, font: font, onContent: onContent, actions: actions
            )
            container.update(font: font, lineNumbers: lineNumbers)
            return container
        }

        func updateUIView(_ uiView: DiffTableContainer, context: Context) {
            // `.scrollDisabled` for a diff inside a page that scrolls, Settings' preview: the page takes the swipe.
            uiView.isScrollEnabled = context.environment.isScrollEnabled
            uiView.table.isScrollEnabled = context.environment.isScrollEnabled
            uiView.update(font: font, lineNumbers: lineNumbers)
            uiView.update(document: document, rows: rows)
            uiView.update(viewed: viewed)
            uiView.update(strip: strip)
            uiView.update(proposedTopInset: topInset, headerReachesTop: headerReachesTop)
            // Only the table extends under the home indicator. The controls stay in the safe area.
            let clearance = DiffStyle.controlsClearance + bottomInset
            if uiView.table.contentInset.bottom != clearance {
                UIView.performWithoutAnimation {
                    uiView.table.contentInset.bottom = clearance
                    uiView.table.verticalScrollIndicatorInsets.bottom = bottomInset
                }
            }
            uiView.update(composing: composing)
            uiView.update(jump: jump)
        }
    }
#endif
