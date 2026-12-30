#if os(iOS)
    import UIKit

    /// Match the cell's drawing attributes for hit testing. UIKit handles ligatures, wrapped lines, tabs and emoji.
    /// The layout is allocated only for a row involved in a selection and belongs to its current configuration.
    @MainActor
    final class DiffTextGeometry {
        static var hits = 0
        static var rects = 0
        static var allocations = 0
        static var inputQueries = 0
        static var codeBuilds = 0
        let view: UITextView
        let range: NSRange
        let indent: Int
        let origin: CGPoint
        private var lastSelection: Range<Int>?
        private var lastRects: [UITextSelectionRect] = []

        static func makeView() -> UITextView {
            let view = UITextView()
            Self.allocations += 1
            view.isEditable = false
            view.isScrollEnabled = false
            view.textContainerInset = .zero
            view.textContainer.lineFragmentPadding = 0
            return view
        }

        init(cell: DiffLineCell, table: UITableView, range: NSRange, wraps: Bool) {
            self.range = range
            let label = cell.label
            let view = cell.selectionView
            view.frame = label.bounds
            view.textContainer.maximumNumberOfLines = label.numberOfLines
            view.textContainer.lineBreakMode = label.lineBreakMode
            view.attributedText = label.attributedText
            view.layoutIfNeeded()
            self.view = view
            let displayed = view.attributedText.length
            // Only wrapping moves leading whitespace into the paragraph style. An unwrapped line can
            // instead lose its tail to the ellipsis, with a direct mapping up to the clipped edge.
            indent = wraps ? max(0, range.length - displayed) : 0
            let box = label.convert(label.bounds, to: table)
            let height = view.sizeThatFits(CGSize(width: box.width, height: .greatestFiniteMagnitude)).height
            origin = CGPoint(x: box.minX, y: box.minY + max(0, (box.height - height) / 2))
        }

        func offset(at point: CGPoint) -> Int {
            let local = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
            guard let position = view.closestPosition(to: local) else { return range.location }
            let offset = view.offset(from: view.beginningOfDocument, to: position)
            if offset == 0, local.x <= 0 {
                return range.location
            }
            if offset == view.attributedText.length {
                return NSMaxRange(range)
            }
            return min(NSMaxRange(range), range.location + indent + offset)
        }

        func position(at offset: Int) -> UITextPosition {
            let local = max(0, min(view.attributedText.length, offset - range.location - indent))
            return view.position(from: view.beginningOfDocument, offset: local) ?? view.endOfDocument
        }

        func caret(at offset: Int) -> CGRect {
            view.caretRect(for: position(at: offset)).offsetBy(dx: origin.x, dy: origin.y)
        }

        func rectangles(for bounds: Range<Int>) -> [UITextSelectionRect] {
            let lower = max(range.location, bounds.lowerBound)
            let upper = min(NSMaxRange(range), bounds.upperBound)
            if bounds == lastSelection {
                return lastRects
            }
            guard lower < upper, let selected = view.textRange(from: position(at: lower), to: position(at: upper))
            else { return [] }
            lastSelection = bounds
            lastRects = view.selectionRects(for: selected).map { rect in
                DiffSelectionRect(
                    rect: rect.rect.offsetBy(dx: origin.x, dy: origin.y),
                    start: rect.containsStart && lower == bounds.lowerBound,
                    end: rect.containsEnd && upper == bounds.upperBound
                )
            }
            return lastRects
        }
    }

    private final class DiffSelectionRect: UITextSelectionRect {
        private let frame: CGRect
        private let start: Bool
        private let end: Bool

        init(rect: CGRect, start: Bool, end: Bool) {
            frame = rect
            self.start = start
            self.end = end
        }

        override var rect: CGRect {
            frame
        }

        override var containsStart: Bool {
            start
        }

        override var containsEnd: Bool {
            end
        }

        override var writingDirection: NSWritingDirection {
            .leftToRight
        }

        override var isVertical: Bool {
            false
        }
    }

    extension DiffTextTable {
        private func geometry(at path: IndexPath) -> DiffTextGeometry? {
            guard let cell = cellForRow(at: path) as? DiffLineCell, let range = code?.ranges[path],
                  let diff
            else { return nil }
            if let cached = cell.selectionGeometry, cached.view.bounds.size == cell.label.bounds.size,
               cached.range == range, cached.origin.x == cell.label.convert(cell.label.bounds, to: self).minX,
               cached.origin.y >= rectForRow(at: path).minY, cached.origin.y < rectForRow(at: path).maxY
            {
                return cached
            }
            let layout = DiffTextGeometry(cell: cell, table: self, range: range, wraps: diff.rows.wraps)
            cell.selectionGeometry = layout
            return layout
        }

        func closestPosition(to point: CGPoint) -> UITextPosition? {
            DiffTextGeometry.hits += 1
            if let path = indexPathForRow(at: point), cellForRow(at: path) is DiffLineCell {
                prepareCode(at: path)
                if let row = geometry(at: path) {
                    return DiffTextPosition(row.offset(at: point))
                }
            }
            let paths = indexPathsForVisibleRows ?? []
            let path = paths.filter { code?.ranges[$0] != nil }.min {
                distance(to: $0, y: point.y) < distance(to: $1, y: point.y)
            }
            guard let path, let row = geometry(at: path) else { return nil }
            return DiffTextPosition(row.offset(at: point))
        }

        private func distance(to path: IndexPath, y coordinate: CGFloat) -> CGFloat {
            let rect = rectForRow(at: path)
            return max(0, rect.minY - coordinate, coordinate - rect.maxY)
        }

        func verticalPosition(from offset: Int, rows: Int) -> UITextPosition? {
            guard let code, let index = code.rowIndex(at: offset) else { return nil }
            let path = code.paths[index]
            guard let current = geometry(at: path) else { return nil }
            let caret = current.caret(at: offset)
            let targetY = caret.midY + CGFloat(rows) * caret.height
            let point = CGPoint(x: caret.minX, y: targetY)
            if rectForRow(at: path).contains(point) {
                return DiffTextPosition(current.offset(at: point))
            }
            let target = index + rows
            guard code.paths.indices.contains(target) else { return nil }
            let next = code.paths[target]
            if let line = geometry(at: next) {
                let rect = rectForRow(at: next)
                let edge = rows < 0 ? rect.maxY - 1 : rect.minY + 1
                return DiffTextPosition(line.offset(at: CGPoint(x: caret.minX, y: edge)))
            }
            guard let source = code.ranges[path], let destination = code.ranges[next] else { return nil }
            let targetOffset = destination.location + min(offset - source.location, destination.length)
            guard targetOffset < NSMaxRange(destination) else { return DiffTextPosition(targetOffset) }
            let character = code.string.rangeOfComposedCharacterSequence(at: targetOffset)
            guard targetOffset != character.location else { return DiffTextPosition(targetOffset) }
            return DiffTextPosition(rows < 0 ? character.location : NSMaxRange(character))
        }

        func caretRect(for position: UITextPosition) -> CGRect {
            guard let position = position as? DiffTextPosition else { return .zero }
            for path in indexPathsForVisibleRows ?? [] {
                guard let range = code?.ranges[path], range.location <= position.offset,
                      position.offset <= NSMaxRange(range)
                else { continue }
                return geometry(at: path)?.caret(at: position.offset) ?? .zero
            }
            return .zero
        }

        func firstRect(for range: UITextRange) -> CGRect {
            selectionRects(for: range).first?.rect ?? caretRect(for: range.start)
        }

        func selectionRects(for range: UITextRange) -> [UITextSelectionRect] {
            DiffTextGeometry.rects += 1
            guard let bounds = (range as? DiffTextRange)?.bounds else { return [] }
            return (indexPathsForVisibleRows ?? []).flatMap { path -> [UITextSelectionRect] in
                guard let row = code?.ranges[path], row.location < bounds.upperBound,
                      NSMaxRange(row) > bounds.lowerBound
                else { return [] }
                return geometry(at: path)?.rectangles(for: bounds) ?? []
            }
        }
    }
#endif
