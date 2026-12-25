#if os(macOS)
    import AppKit

    /// A position in a visible code row, measured in UTF-16 as in AppKit. The table recycles its views, so a
    /// selection stores positions in the current row order and never retains a cell or lays out the entire diff.
    struct DiffPosition: Comparable {
        let row: Int
        let offset: Int

        static func < (lhs: Self, rhs: Self) -> Bool {
            (lhs.row, lhs.offset) < (rhs.row, rhs.offset)
        }
    }

    struct DiffSelection {
        let anchor: DiffPosition
        let head: DiffPosition

        var range: ClosedRange<DiffPosition> {
            min(anchor, head) ... max(anchor, head)
        }

        func characters(in row: Int, length: Int) -> NSRange? {
            let bounds = range
            guard (bounds.lowerBound.row ... bounds.upperBound.row).contains(row) else {
                return nil
            }
            let start = row == bounds.lowerBound.row ? min(length, bounds.lowerBound.offset) : 0
            let end = row == bounds.upperBound.row ? min(length, bounds.upperBound.offset) : length
            return NSRange(location: start, length: end - start)
        }
    }

    extension DiffTableContainer {
        func code(at row: Int) -> DiffRows.Row? {
            guard items.indices.contains(row), case let .row(section, index) = items[row] else {
                return nil
            }
            let item = self.row(section: section, row: index)
            return item.codeLine == nil ? nil : item
        }

        /// Skip headers, comments and hidden rows. Preserve source indentation even when wrapping moves the
        /// leading whitespace into the paragraph style. Pieces of one long line have no newline between them.
        func selectedCode(_ selection: DiffSelection) -> String {
            var result = ""
            var previousLine: Int?
            for row in selection.range.lowerBound.row ... selection.range.upperBound.row {
                guard let code = code(at: row), let line = code.codeLine else {
                    continue
                }
                let text: String
                if case let .piece(_, piece) = code {
                    text = document.codeText(ofLine: line, piece: piece)
                } else if rows.wraps {
                    text = document.codeText(ofLine: line, piece: 0)
                } else {
                    text = document.codeText(of: document.lines[line], limit: DiffDocument.columns)
                }
                let source = text as NSString
                guard let range = selection.characters(in: row, length: source.length) else {
                    continue
                }
                if let previousLine, previousLine != line {
                    result.append("\n")
                }
                result.append(source.substring(with: range))
                previousLine = line
            }
            return result
        }
    }
#endif
