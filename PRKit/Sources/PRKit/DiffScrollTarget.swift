/// Whether a table shows a row, by the counts the table itself holds. UIKit throws, and the app ends, on a scroll to a
/// row it doesn't show: a line of a folded file is in the diff's rows but not on screen, and the keyboard's arrival can
/// come after the file folds (build 344's crash on the comment box's line).
enum DiffScrollTarget {
    static func isShown(section: Int, row: Int, sections: Int, rowsIn: (Int) -> Int) -> Bool {
        section >= 0 && section < sections && row >= 0 && row < rowsIn(section)
    }
}
