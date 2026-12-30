import Foundation

/// The text UIKit can select, in the table's current order. Built on first use, outside the scroll and cell paths.
/// Offsets are UTF-16 for UITextInput. A row's range includes the source indentation even when wrapping draws
/// that indentation in the paragraph style. Only a change of logical line inserts a newline.
struct DiffSelectableText {
    let string: NSString
    let ranges: [IndexPath: NSRange]
    let paths: [IndexPath]
    let isComplete: Bool

    /// A press needs only the nearby code. Expand this window when a drag leaves it or Select All needs every row.
    init(document: DiffDocument, rows: DiffRows, visibleSections: [Int], around focus: IndexPath? = nil) {
        var text = ""
        var ranges: [IndexPath: NSRange] = [:]
        var paths: [IndexPath] = []
        var offset = 0
        var previous: Int?
        let total = visibleSections.reduce(0) { $0 + rows.files[$1].rows.count }
        let window = total > 256 ? focus : nil
        isComplete = window == nil
        sections: for section in visibleSections {
            let file = rows.files[section].rows
            var indices = file.indices
            if let window {
                guard section == window.section else { continue }
                indices = max(0, window.item - 128) ..< min(file.count, window.item + 128)
            }
            for index in indices {
                if index.isMultiple(of: 256), Task.isCancelled {
                    break sections
                }
                let row = file[index]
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

    /// Only a complete, uncancelled snapshot may replace the active selection window.
    @concurrent static func full(
        document: DiffDocument, rows: DiffRows, visibleSections: [Int]
    ) async -> sending DiffSelectableText? {
        guard !Task.isCancelled else { return nil }
        let index = DiffSelectableText(document: document, rows: rows, visibleSections: visibleSections)
        return Task.isCancelled ? nil : index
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
