import Foundation

/// The text UIKit can select, in the table's current order. Built on first use, outside the scroll and cell paths.
/// Offsets are UTF-16 for UITextInput. A row's range includes the source indentation even when wrapping draws
/// that indentation in the paragraph style. Only a change of logical line inserts a newline.
struct DiffSelectableText {
    let string: NSString
    let ranges: [IndexPath: NSRange]
    let paths: [IndexPath]

    init(document: DiffDocument, rows: DiffRows, visibleSections: [Int]) {
        var text = ""
        var ranges: [IndexPath: NSRange] = [:]
        var paths: [IndexPath] = []
        var offset = 0
        var previous: Int?
        for section in visibleSections {
            for (index, row) in rows.files[section].rows.enumerated() {
                guard let line = row.codeLine else { continue }
                let source = document.lines[line]
                switch source.kind {
                case .file, .meta, .hunk: continue
                case .added, .removed, .context: break
                }
                if let previous, previous != line {
                    text.append("\n")
                    offset += 1
                }
                let code: String
                if case let .piece(_, piece) = row {
                    code = document.codeText(ofLine: line, piece: piece)
                } else if rows.wraps {
                    code = document.codeText(ofLine: line, piece: 0)
                } else {
                    code = document.codeText(of: source)
                }
                let length = code.utf16.count
                let path = IndexPath(item: index, section: section)
                paths.append(path)
                ranges[path] = NSRange(location: offset, length: length)
                text.append(code)
                offset += length
                previous = line
            }
        }
        string = text as NSString
        self.ranges = ranges
        self.paths = paths
    }

    /// Row starts are monotonic. Keyboard movement must not walk the entire file for each key repeat.
    func rowIndex(at offset: Int) -> Int? {
        var lower = 0
        var upper = paths.count
        while lower < upper {
            let middle = (lower + upper) / 2
            guard let range = ranges[paths[middle]] else { return nil }
            if offset < range.location {
                upper = middle
            } else if offset > NSMaxRange(range) {
                lower = middle + 1
            } else {
                return middle
            }
        }
        return nil
    }
}
