import Foundation

/// The text UIKit can select, in the table's current order. Built on first use, outside the scroll and cell paths.
/// Offsets are UTF-16 for UITextInput. A row's range includes the source indentation even when wrapping draws
/// that indentation in the paragraph style. Only a change of logical line inserts a newline.
struct DiffSelectableText {
    let string: NSString
    let ranges: [IndexPath: NSRange]

    init(document: DiffDocument, rows: DiffRows, visibleSections: [Int]) {
        var text = ""
        var ranges: [IndexPath: NSRange] = [:]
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
                ranges[IndexPath(item: index, section: section)] = NSRange(location: offset, length: length)
                text.append(code)
                offset += length
                previous = line
            }
        }
        string = text as NSString
        self.ranges = ranges
    }
}
