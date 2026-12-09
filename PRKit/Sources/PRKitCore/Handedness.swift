import Foundation

/// Which hand the person holds the device with, saved on the device. Defaults to `.right`.
/// Controls thumb-zone primary triage actions, floating diff controls, composer primary-button placement,
/// and split-pane ergonomics on wide/unfolded displays.
public enum Handedness: String, CaseIterable, Identifiable, Codable, Sendable {
    case right
    case left

    public static let storageKey = "prkit.handedness"
    public static let defaultValue: Handedness = .right

    public var id: Self {
        self
    }

    public var toggled: Handedness {
        self == .right ? .left : .right
    }

    public var title: String {
        switch self {
        case .right: "Right-handed"
        case .left: "Left-handed"
        }
    }

    public var shortTitle: String {
        switch self {
        case .right: "Right"
        case .left: "Left"
        }
    }

    public var switchTitle: String {
        switch self {
        case .right: "Switch to Left-handed"
        case .left: "Switch to Right-handed"
        }
    }

    /// Parses a stored or launch-argument string leniently, defaulting to `.right`.
    public static func parse(_ raw: String?) -> Handedness {
        guard let normalized = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return defaultValue
        }
        switch normalized {
        case "left", "left-handed", "lefthanded", "l":
            return .left
        case "right", "right-handed", "righthanded", "r":
            return .right
        default:
            return defaultValue
        }
    }
}

/// Platform-neutral horizontal edge for pure Foundation policy calculations.
public enum HandednessEdge: String, Equatable, Sendable {
    case leading
    case trailing
}

/// Pane ordering for wide/unfolded split-pane PR review.
public enum PRSplitPaneOrder: Equatable, Sendable {
    /// PR Queue on the leading side, live PR Detail / Code Diff on the trailing side (right-handed default).
    case queueLeadingDetailTrailing
    /// Live PR Detail / Code Diff on the leading side, PR Queue on the trailing side (left-handed).
    case detailLeadingQueueTrailing
}

/// The three adaptive viewport geometries across iPhone, iPhone Duo, and iPad:
/// - `.compact`: Folded outer display, standard iPhone, or Split View half (`horizontalSizeClass == .compact`).
/// - `.unfoldedPortrait`: Regular-width medium portrait canvas (~740–899pt wide, taller than wide) where a
///   permanent side-by-side split would cramp reading/diffs; focuses the open PR with a collapsible overlay Queue.
/// - `.unfoldedLandscape`: Wide regular canvas (>= 900pt wide, or landscape regular width >= 840pt) where permanent
///   side-by-side Queue + PR Detail split-pane review auto-expands cleanly.
public enum PRLayoutGeometry: String, Equatable, Sendable {
    case compact
    case unfoldedPortrait
    case unfoldedLandscape

    /// Minimum width for a portrait regular canvas to keep a permanent side-by-side split (e.g. 13-inch iPad Portrait).
    public static let wideSplitMinWidth: Double = 900

    /// Minimum width for a landscape regular canvas (wider than tall) to expand the permanent side-by-side split.
    public static let landscapeSplitMinWidth: Double = 840

    /// Maximum physical width of a compact outer display (e.g. folded iPhone Duo `359.3×522.7pt`), kept below
    /// standard tall iPhones (`375×667pt`..`440×956pt`).
    public static let outerCompactMaxWidth: Double = 370

    /// Maximum physical height of a compact outer display (`522.7pt`), kept below standard tall iPhones (`>= 667pt`)
    /// and iPad Split View columns (`>= 744pt`).
    public static let outerCompactMaxHeight: Double = 600

    /// Maximum horizontal width considered tight (e.g. `~300pt` outer safe canvas beside a `~60pt` vertical side rail,
    /// or an ultra-narrow `320pt` column), kept below standard tall iPhones (`>= 375pt`).
    public static let tightCompactMaxWidth: Double = 340

    /// Whether the physical dimensions match a compact short outer display (portrait or landscape) without
    /// false-triggering on tall iPhones (`375×667`..`440×956pt`) or iPad Split View.
    public static func isCompactOuterDisplay(width: Double, height: Double) -> Bool {
        guard width > 0, height > 0 else {
            return false
        }
        let shortSide = min(width, height)
        let longSide = max(width, height)
        return shortSide <= outerCompactMaxWidth && longSide <= outerCompactMaxHeight
    }

    /// Whether the effective horizontal canvas is tight enough to need lean horizontal chrome (`<= 340pt`).
    public static func isTightHorizontalWidth(_ width: Double) -> Bool {
        width > 0 && width <= tightCompactMaxWidth
    }

    public static func classify(
        isRegularWidth: Bool,
        width: Double,
        height: Double
    ) -> PRLayoutGeometry {
        guard isRegularWidth, width > 0, height > 0 else {
            return .compact
        }
        if isCompactOuterDisplay(width: width, height: height) || isTightHorizontalWidth(width) {
            return .compact
        }
        if width >= wideSplitMinWidth || (width > height && width >= landscapeSplitMinWidth) {
            return .unfoldedLandscape
        }
        return .unfoldedPortrait
    }

    /// Whether the permanent side-by-side Queue + PR Detail split pane is expanded by default.
    public var keepsPermanentSplit: Bool {
        self == .unfoldedLandscape
    }

    /// Whether an open PR stays focused as a single spacious reading/diff view with a collapsible overlay Queue.
    public var focusesOpenPRWithOverlayQueue: Bool {
        self == .unfoldedPortrait
    }
}

/// Physical outer-display calibration flags for short/narrow viewports such as the folded iPhone Duo outer screen
/// (`359.3×522.7pt` window, `~300×522.7pt` safe canvas beside a `~60pt` vertical side rail).
public struct PRCompactViewport: Equatable, Sendable {
    /// Both dimensions fall inside the compact outer-display envelope (`<= 370pt` short side, `<= 600pt` long side).
    public let isOuterCompact: Bool
    /// Effective horizontal width is tight (`<= 340pt`) or compressed by a vertical side rail on an outer display.
    public let isTightHorizontal: Bool
    /// Viewport height is short (`<= 600pt`) so vertical chrome should stay lean.
    public let isShortVertical: Bool

    public init(isOuterCompact: Bool, isTightHorizontal: Bool, isShortVertical: Bool) {
        self.isOuterCompact = isOuterCompact
        self.isTightHorizontal = isTightHorizontal
        self.isShortVertical = isShortVertical
    }

    public static let standard = PRCompactViewport(
        isOuterCompact: false,
        isTightHorizontal: false,
        isShortVertical: false
    )

    public static func measure(
        width: Double,
        height: Double,
        verticalToolbarEdge: HandednessEdge? = nil
    ) -> PRCompactViewport {
        guard width > 0, height > 0 else {
            return PRCompactViewport(
                isOuterCompact: false,
                isTightHorizontal: verticalToolbarEdge != nil,
                isShortVertical: false
            )
        }
        let isOuter = PRLayoutGeometry.isCompactOuterDisplay(width: width, height: height)
        let isTight = PRLayoutGeometry.isTightHorizontalWidth(width) || (isOuter && verticalToolbarEdge != nil)
        let isShort = height <= PRLayoutGeometry.outerCompactMaxHeight
        return PRCompactViewport(
            isOuterCompact: isOuter,
            isTightHorizontal: isTight,
            isShortVertical: isShort
        )
    }

    /// True when cards, headers, and action bars should use lean horizontal insets to prevent clipping on `~300pt`
    /// outer canvases while leaving standard tall iPhones (`>= 375pt`) untouched.
    public var usesTightHorizontalChrome: Bool {
        isTightHorizontal || isOuterCompact
    }
}

/// Primary thumb-zone triage actions on a PR screen.
public enum PRTriageActionKind: String, CaseIterable, Identifiable, Equatable, Sendable {
    case reviewChanges
    case merge
    case approve
    case askAI
    case nextPR

    public var id: Self {
        self
    }
}

/// Pure layout and ergonomic decisions driven by `Handedness` and compact/vertical toolbar context.
public enum HandednessPolicy {
    /// The side closest to the user's primary thumb.
    public static func thumbEdge(for handedness: Handedness) -> HandednessEdge {
        switch handedness {
        case .right: .trailing
        case .left: .leading
        }
    }

    /// The side opposite the user's primary thumb.
    public static func oppositeEdge(for handedness: Handedness) -> HandednessEdge {
        switch handedness {
        case .right: .leading
        case .left: .trailing
        }
    }

    /// Split-pane ordering on unfolded Duo and iPad regular widths: places the active PR Detail & triage
    /// controls directly under the user's chosen hand.
    public static func splitPaneOrder(for handedness: Handedness) -> PRSplitPaneOrder {
        switch handedness {
        case .right: .queueLeadingDetailTrailing
        case .left: .detailLeadingQueueTrailing
        }
    }

    /// Edge from which the diff's Files & Key Lines panel opens (overlay sheet edge and wide-screen column side).
    public static func diffPanelEdge(for handedness: Handedness) -> HandednessEdge {
        thumbEdge(for: handedness)
    }

    /// Canonical priority from most primary (closest to thumb edge) to secondary (furthest from thumb edge).
    public static let canonicalPriority: [PRTriageActionKind] = [
        .reviewChanges,
        .merge,
        .approve,
        .askAI,
        .nextPR,
    ]

    /// Visual left-to-right order of thumb-zone triage controls so the highest-priority controls always sit
    /// closest to the chosen thumb edge (trailing/rightmost for right-handed, leading/leftmost for left-handed).
    public static func triageActionOrder(
        for handedness: Handedness,
        available: [PRTriageActionKind]
    ) -> [PRTriageActionKind] {
        let allowed = Set(available)
        let prioritized = canonicalPriority.filter { allowed.contains($0) }
        switch handedness {
        case .right:
            return Array(prioritized.reversed())
        case .left:
            return prioritized
        }
    }

    /// Whether the inline composer's primary submit button sits on the leading edge.
    /// In right-handed mode, Approve keeps its established leading placement while other actions stay trailing;
    /// in left-handed mode, every primary submit button sits on the leading thumb edge.
    public static func sendButtonAtLeading(for handedness: Handedness, isApproveAction: Bool) -> Bool {
        switch handedness {
        case .right: isApproveAction
        case .left: true
        }
    }

    /// Whether compact/vertical toolbar rails are active and toolbar/search pills must use tight non-overflowing layouts.
    public static func usesCompactRailLayout(
        isCompactWidth: Bool,
        verticalToolbarEdge: HandednessEdge?
    ) -> Bool {
        isCompactWidth || verticalToolbarEdge != nil
    }

    /// Whether the PR page anchors the bottom `PRThumbTriageBar` (Review, Merge, Approve, Ask AI, Next PR).
    /// Shown only on compact foldable outer displays (`<= 370×600pt` on iOS, portrait or landscape, in compact width);
    /// hidden on standard tall iPhones (portrait or landscape), iPad (full, split, Slide Over), and macOS, where
    /// Review, Approve, Merge, and Ask AI already live in-page or in the toolbar and Next PR lives in the toolbar.
    public static func showsThumbTriageBar(
        isMac: Bool,
        isRegularWidth: Bool,
        width: Double,
        height: Double
    ) -> Bool {
        guard !isMac, !isRegularWidth, width > 0, height > 0 else {
            return false
        }
        return PRLayoutGeometry.isCompactOuterDisplay(width: width, height: height)
    }

    /// Whether the PR toolbar shows the lightweight `Next PR` button instead of `PRThumbTriageBar`.
    /// Keeps `Next PR` directly reachable on every non-outer layout whenever another PR exists in the queue,
    /// without duplicating the control on compact outer displays where `PRThumbTriageBar` already holds it.
    public static func showsNextPRToolbarButton(
        isMac: Bool,
        isRegularWidth: Bool,
        width: Double,
        height: Double,
        hasNextPR: Bool
    ) -> Bool {
        hasNextPR && !showsThumbTriageBar(
            isMac: isMac,
            isRegularWidth: isRegularWidth,
            width: width,
            height: height
        )
    }

    /// Whether the system vertical toolbar rail sits on the same edge as the user's primary thumb.
    public static func verticalRailMatchesThumb(
        handedness: Handedness,
        verticalToolbarEdge: HandednessEdge?
    ) -> Bool {
        guard let verticalToolbarEdge else {
            return false
        }
        return verticalToolbarEdge == thumbEdge(for: handedness)
    }

    /// Whether the given horizontal edge borders the system vertical side rail and should keep extra edge clearance.
    public static func usesExtraRailClearance(
        edge: HandednessEdge,
        verticalToolbarEdge: HandednessEdge?
    ) -> Bool {
        verticalToolbarEdge == edge
    }

    /// Responsive PR Queue sidebar width for split-pane PR review on unfolded Duo and iPad regular widths.
    public static func splitSidebarWidth(in totalWidth: Double) -> Double {
        guard totalWidth > 0 else {
            return 320
        }
        let proportional = (totalWidth * 0.36).rounded(.down)
        return min(360, max(280, proportional))
    }

    /// Reads the persisted handedness preference from an injectable key-value store, defaulting to `.right`.
    public static func load(from store: any PRKeyValueStore) -> Handedness {
        Handedness.parse(store.object(forKey: Handedness.storageKey) as? String)
    }

    /// Persists the handedness preference into an injectable key-value store.
    public static func save(_ handedness: Handedness, to store: any PRKeyValueStore) {
        store.set(handedness.rawValue, forKey: Handedness.storageKey)
    }
}
