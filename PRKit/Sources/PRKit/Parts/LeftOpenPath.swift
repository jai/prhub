/// What a `TabStack` had open when the Mac's sidebar took its tab away, and what it opens as the tab comes back.
///
/// A link can open a screen while the tab is away. That newer path wins over the one the tab was left with, whichever
/// of the link and the tab's return comes first.
struct LeftOpenPath<Path: Equatable> {
    private var left: Path?

    mutating func leave(_ path: Path) {
        left = path
    }

    /// The path to open again, now that `current` is set: `nil` when the tab never went, or has nothing to show.
    mutating func comeBack(to current: Path, empty: Path) -> Path? {
        guard let left else {
            return nil
        }
        self.left = nil
        let open = current == empty ? left : current
        return open == empty ? nil : open
    }

    /// The path once the new stack is up: `open`, unless a link has set another since the stack was emptied.
    static func reopened(_ open: Path, over current: Path, empty: Path) -> Path {
        current == empty ? open : current
    }
}
