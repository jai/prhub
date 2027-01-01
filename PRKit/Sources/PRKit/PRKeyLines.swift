import DurableNetworking
import PRKitCore
import PRKitDesign
import SwiftUI

extension PRKeyLines {
    /// v5: an answer that includes the title and description's AI slop check.
    /// Additive fields (severity, suggestedFix, alternative, proof, tests) need no bump: old answers lack them and decode fine.
    static func cacheKey(for ref: PullRequestRef, head: String, context: Int) -> InboxKey {
        InboxKey("key-lines-v5-\(ref.repo)/\(ref.number)/\(head)/\(context)")
    }
}

/// Where a reviewer should look in a PR, from the model through the Worker (`worker/src/ai.ts`). Every item is a line
/// the diff shows, so a tap always lands.
public struct PRKeyLines: Decodable, Sendable {
    public static let defaultContext = 100

    /// "1 key line", "3 key lines": how many a diff has, where none is selected.
    static func counted(_ count: Int) -> String {
        "\(count) key line\(count == 1 ? "" : "s")"
    }

    /// Returns `items` sorted deterministically top-to-bottom matching the diff's file order (`files` index) and
    /// ascending line number within each file. Items whose path does not match a file in `files` follow at the end,
    /// grouped deterministically by path and line number.
    static func ordered(_ items: [Item], files: [String]) -> [Item] {
        guard items.count > 1 else {
            return items
        }
        let fileOrder = Dictionary(files.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        return items.enumerated().sorted { lhs, rhs in
            let lhsRank = fileOrder[lhs.element.path]
            let rhsRank = fileOrder[rhs.element.path]
            switch (lhsRank, rhsRank) {
            case let (left?, right?) where left != right:
                return left < right
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            case (.none, .none) where lhs.element.path != rhs.element.path:
                return lhs.element.path < rhs.element.path
            default:
                break
            }
            if lhs.element.line != rhs.element.line {
                return lhs.element.line < rhs.element.line
            }
            let lhsSide = lhs.element.side == PRDiffSide.left.rawValue ? 0 : 1
            let rhsSide = rhs.element.side == PRDiffSide.left.rawValue ? 0 : 1
            if lhsSide != rhsSide {
                return lhsSide < rhsSide
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    public struct Item: Decodable, Identifiable, Sendable {
        public let path: String
        public let line: Int
        public let side: String
        public let kind: String
        public let why: String
        /// `blocker`, `should_fix`, `nit`, or `by_design`; nil on older answers.
        public let severity: String?
        /// One sentence: what to do about it; nil on older answers.
        public let suggestedFix: String?
        /// Decision kind only: the simpler or more standard approach; nil on older answers or non-decision items.
        public let alternative: String?
        /// Decision kind only: why the PR chose its path instead; nil on older answers or non-decision items.
        public let alternativeWhy: String?

        public init(
            path: String, line: Int, side: String, kind: String, why: String,
            severity: String? = nil, suggestedFix: String? = nil,
            alternative: String? = nil, alternativeWhy: String? = nil
        ) {
            self.path = path
            self.line = line
            self.side = side
            self.kind = kind
            self.why = why
            self.severity = severity
            self.suggestedFix = suggestedFix
            self.alternative = alternative
            self.alternativeWhy = alternativeWhy
        }

        public var id: String {
            "\(path):\(side):\(line)"
        }
    }

    public let items: [Item]
    /// The PR at a glance, made with the key lines (`PRKeyLinesSummaryCard.swift`): absent on an older answer.
    public let summary: Summary?
    public let context: Int
    /// Files too big to send, named so a short list isn't read as a whole one.
    public let leftOut: [String]
}

public struct PRRewrite: Decodable, Sendable {
    public let body: String
    public let hadTicket: Bool
}

/// A Worker job that failed, in its own words. `moved`: the PR has a newer commit than the one asked about.
public struct PRAIFailure: Decodable, Sendable {
    public let error: String
    public let moved: Bool?
    let code: String?
}

/// The PR moved on past the commit the answer was asked for: read it again and ask at the newest.
struct PRAIHeadMoved: Error {}

extension Error {
    /// A failure that passes: no network, a slow or dropped request, the Worker briefly down or busy. Reading an AI
    /// answer changes nothing, so it is read again rather than shown.
    var isPassingAIFailure: Bool {
        if let error = self as? URLError {
            return [
                .timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost, .cannotFindHost,
                .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff, .callIsActive, .secureConnectionFailed,
            ].contains(error.code)
        }
        if let error = self as? PRWorkerError {
            return error == .unavailable || error == .limited
        }
        return false
    }
}

/// The key lines page of the navigator: what to look at first, and how much code the model read to choose.
struct PRKeyLinesList: View {
    private static let picks: [(title: String, context: Int)] = [
        ("Diff only", 0), ("±10", 10), ("±100", 100), ("Full", -1),
    ]

    let session: PRSession
    let document: DiffDocument
    @State private var customContext = ""
    @Environment(\.pullRequestOpener) private var opener

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.sm) {
                contextPicker
                content
            }
            .padding(PRStyle.inset)
        }
        // The list's page, so each key line's card stands off it (DESIGN.md, A key line).
        .background(Color.groundList)
        .keyLinesReadToTheFoot()
    }

    private var contextPicker: some View {
        ScrollView(.horizontal) {
            HStack(spacing: Space.sm) {
                ForEach(Self.picks, id: \.context) { pick in
                    Button(pick.title) { session.setContextLines(pick.context) }
                        .buttonStyle(PRButtonStyle(session.contextLines == pick.context ? .primary : .secondary))
                        .lineLimit(1)
                        .accessibilityIdentifier("key-lines-context-\(pick.context)")
                }
                TextField("±", text: $customContext)
                    .font(.appFootnote.monospacedDigit())
                    .numericKeyboard()
                    .multilineTextAlignment(.center)
                    .frame(width: 48, height: PRStyle.controlHeight)
                    .background(
                        Color.groundFill,
                        in: .rect(cornerRadius: PRStyle.controlRadius, style: .continuous)
                    )
                    .onSubmit {
                        if let context = Int(customContext), context >= -1 {
                            session.setContextLines(context)
                        }
                    }
                    .accessibilityLabel("Lines of context")
                    .accessibilityIdentifier("key-lines-context-custom")
            }
        }
        .scrollIndicators(.hidden)
    }

    @ViewBuilder private var content: some View {
        switch session.keyLines {
        case .working where !session.model.network.isOnline:
            // The read goes on every few seconds and lands when the network is back; a spinner would say it is coming.
            Label("Key lines need a network. They show when it's back.", systemImage: AppIcon.offline.symbol)
                .font(.appCaption)
                .foregroundStyle(Color.toneWaiting)
                .accessibilityIdentifier("key-lines-offline")
        case .working:
            HStack(spacing: Space.sm) {
                ProgressView()
                    .controlSize(.small)
                Text("Reading the change…")
                    .font(.appCaption)
                    .foregroundStyle(.secondary)
            }
        case let .failed(reason):
            VStack(alignment: .leading, spacing: Space.sm) {
                Text(reason)
                    .font(.appFootnote)
                    .foregroundStyle(Color.toneBad)
                Button("Try again") { Task { await session.loadKeyLines(retry: true) } }
                    .buttonStyle(PRButtonStyle(.secondary))
            }
        case let .ready(lines):
            let items = session.keyLineItems
            VStack(alignment: .leading, spacing: Space.sm) {
                if let summary = lines.summary {
                    PRKeyLinesSummaryCard(summary: summary) { session.show($0) }
                }
                if !items.isEmpty {
                    Text("\(session.reviewedKeyLineCount) of \(items.count) reviewed")
                        .font(.appCaption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                        .accessibilityIdentifier("key-lines-reviewed-count")
                }
                ForEach(items) { item in
                    PRKeyLineRow(
                        item: item, isSelected: session.selectedKeyLine?.id == item.id,
                        isReviewed: session.isReviewed(item), show: { session.show(item) },
                        explain: session.offersAsk ? { session.explain(item, in: document) } : nil,
                        setReviewed: { session.setReviewed($0, item) },
                        isAdded: session.pendingComment(on: item) != nil,
                        // A comment the review already has with no line in the diff is on the PR's page: back to it.
                        addToReview: session.offersAddToReview(item) ? {
                            if session.addToReview(item) == .listedOnThePage {
                                opener?.stack.back()
                            }
                        } : nil
                    )
                }
                if !lines.leftOut.isEmpty {
                    Text("Too big to read: \(lines.leftOut.joined(separator: ", "))")
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

private extension View {
    /// The last key line reads down to the tab bar. Without this the phone blurs the foot of the list for the height
    /// of the review bar under the panel, over the last line's words (Jai's picture, 2026-11-25).
    func keyLinesReadToTheFoot() -> some View {
        #if os(iOS)
            scrollEdgeEffectHidden(true, for: .bottom)
        #else
            self
        #endif
    }
}

/// One key line in the list, a card of its own: a heading line (its tick first, as a file's viewed mark is in Files;
/// its kind; then Copy, Add to review and Explain, away from the tick), then where it is on a line to itself, cut in
/// the middle so the file's name and the line stay, then why it matters across the whole card. A tap anywhere but a
/// control shows the line.
struct PRKeyLineRow: View {
    let item: PRKeyLines.Item
    let isSelected: Bool
    let isReviewed: Bool
    let show: () -> Void
    /// Nil where Ask AI is off: no Explain.
    let explain: (() -> Void)?
    let setReviewed: (Bool) -> Void
    /// The review has a pending comment on this line: Add to review is ticked, and shows it.
    var isAdded = false
    /// Nil where no comment on this line can be kept: no Add to review.
    var addToReview: (() -> Void)?
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        // A ticked line's words fade; its controls stay.
        let words = isReviewed ? PRStyle.doneOpacity : 1
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                PRKeyLineCheck(
                    isReviewed: isReviewed, toggle: { setReviewed(!isReviewed) },
                    identifier: "key-line-reviewed-\(item.id)"
                )
                HStack(spacing: Space.xs) {
                    StatusChip(text: item.kindTitle, tint: item.kindTint)
                    if let title = item.severityTitle {
                        StatusChip(text: title, tint: item.severityTint)
                    }
                }
                .opacity(words)
                .frame(maxWidth: .infinity, minHeight: PRStyle.rowHeight, alignment: .leading)
                .contentShape(.rect)
                .onTapGesture(perform: show)
                .accessibilityHidden(true)
                if !textSize.isAccessibilitySize {
                    controls
                }
            }
            // In the largest text the controls have a line of their own: beside the tick and the kind they ran off
            // the card.
            if textSize.isAccessibilitySize {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    controls
                }
            }
            PRSelectableAction(action: show) {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(verbatim: "\(item.path):\(item.line)")
                        .font(.appCaption.monospaced())
                        .foregroundStyle(.secondary)
                        // One line, and in the largest text up to three: there one line holds a dozen letters.
                        .lineLimit(textSize.isAccessibilitySize ? 3 : 1)
                        .truncationMode(.middle)
                        .multilineTextAlignment(.leading)
                    Text(item.why)
                        .font(.appFootnote)
                        .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding([.horizontal, .bottom], PRStyle.inset)
                .opacity(words)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(item.kindTitle)\(item.severityTitle.map { ", \($0)" } ?? ""), \(item.path):\(item.line), \(item.why)")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityIdentifier("key-line-\(item.id)")
            .contextMenu {
                Button("Copy", systemImage: AppIcon.copy.symbol) { Pasteboard.copy(item.why) }
            }
        }
        .background(isSelected ? Color(platform: DiffStyle.selectedLine) : .clear)
        .prCard()
    }

    /// Copy, Add to review and Explain: each its icon, a finger's width, with its words as its label.
    @ViewBuilder private var controls: some View {
        control("Copy", icon: .copy, id: "key-line-copy-\(item.id)") { Pasteboard.copy(item.why) }
            .accessibilityLabel("Copy \(item.path):\(item.line)")
        if let addToReview {
            // Its words are the same ticked or not; only the icon says the review has the comment.
            control(
                PRKeyLineAddButton.title, icon: PRKeyLineAddButton.icon(isAdded: isAdded),
                id: "key-line-add-\(item.id)", action: addToReview
            )
            .contentTransition(.symbolEffect(.replace))
            .accessibilityLabel("\(PRKeyLineAddButton.title), \(item.path):\(item.line)")
            .accessibilityValue(PRKeyLineAddButton.value(isAdded: isAdded))
        }
        if let explain {
            control("Explain", icon: .askAI, id: "key-line-explain-\(item.id)", action: explain)
                .accessibilityLabel("Explain \(item.path):\(item.line)")
        }
    }

    private func control(_ title: String, icon: AppIcon, id: String, action: @escaping () -> Void) -> some View {
        // The whole square is the button, as the tick's is: around the button, only the icon itself took the tap.
        Button(action: action) {
            Label(title, systemImage: icon.symbol)
                .labelStyle(.iconOnly)
                .font(.appFootnote)
                .foregroundStyle(Color.primary)
                // A finger's width at least, and room beside the icon when the text is large.
                .padding(.horizontal, Space.sm)
                .frame(minWidth: PRStyle.rowHeight, minHeight: PRStyle.rowHeight)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}

enum PRNavigatorPage: String, CaseIterable, Identifiable {
    case files = "Files"
    case keyLines = "Key lines"

    var id: Self {
        self
    }
}

/// Finds a place in the diff: its files or its key lines, in the `sidePanel` over the code on compact screens or in a
/// trailing column beside it where there is room. Picking one closes the overlay and keeps the column open.
struct PRNavigator: View {
    @Bindable var session: PRSession
    let document: DiffDocument
    let files: [DiffRows.File]
    /// Given when the panel sits beside the diff without a scrim: draws a close button in the header and closes on Esc.
    var onClose: (() -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            // Files alone when the Worker has no key lines and the host has no way to turn them on.
            if session.showsKeyLinesPage {
                HStack(spacing: Space.sm) {
                    Picker("Navigator", selection: $session.navigatorPage) {
                        ForEach(PRNavigatorPage.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    if let onClose {
                        closeButton(onClose)
                    }
                }
                .padding(PRStyle.inset)
                Divider()
            } else if let onClose {
                HStack(spacing: Space.sm) {
                    Text("Files")
                        .font(.appSubheadline.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    closeButton(onClose)
                }
                .padding(.horizontal, PRStyle.inset)
                .padding(.vertical, Space.sm)
                Divider()
            }
            switch session.shownNavigatorPage {
            case .files:
                PRFileList(files: files, viewed: session.viewedFiles) { session.show(file: $0) }
                Divider()
                filesFoot
            case .keyLines:
                if let hint = session.keyLinesHint {
                    PRKeyLinesOff(hint: hint)
                } else {
                    PRKeyLinesList(session: session, document: document)
                }
            }
        }
        .background(Color.groundCard)
        // The panel sets its own width: a wide screen's readable margins are not for it.
        .contentMargins(.horizontal, 0, for: .scrollContent)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("diff-panel")
        #if os(macOS)
            .onExitCommand { onClose?() }
        #endif
    }

    private func closeButton(_ close: @escaping () -> Void) -> some View {
        Button(action: close) {
            Label("Close panel", systemImage: AppIcon.close.symbol)
                .labelStyle(.iconOnly)
                .font(.appFootnote)
                .foregroundStyle(Color.inkQuiet)
                .frame(width: PRStyle.controlHeight, height: PRStyle.controlHeight)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Close panel (Esc)")
        .accessibilityLabel("Close panel")
        .accessibilityIdentifier("diff-panel-close")
    }

    private var filesFoot: some View {
        let changedOnly = session.changedLinesOnly
        let wraps = session.longLines.wraps
        return VStack(alignment: .leading, spacing: Space.sm) {
            Button("Changed lines only", systemImage: (changedOnly ? AppIcon.viewFilterOn : AppIcon.viewFilter).symbol) {
                session.setChangedLinesOnly(!changedOnly)
            }
            .buttonStyle(PRButtonStyle(.secondary))
            .accessibilityIdentifier("diff-changed-only")
            .accessibilityValue(changedOnly ? "on" : "off")
            Button("Wrap lines", systemImage: (wraps ? AppIcon.wrapLinesOn : AppIcon.wrapLines).symbol) {
                session.setWrapsLongLines(!wraps)
            }
            .buttonStyle(PRButtonStyle(.secondary))
            .accessibilityIdentifier("diff-wrap-lines")
            .accessibilityValue(wraps ? "on" : "off")
            Text(session.summary(document))
                .font(.appCaption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("diff-summary")
        }
        .padding(PRStyle.inset)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The Key lines page while key lines are off: the host's words for why, and its link that turns them on.
struct PRKeyLinesOff: View {
    let hint: PREmptyHint

    var body: some View {
        ContentUnavailableView {
            Label(hint.title, systemImage: AppIcon.keyLinesOff.symbol)
        } description: {
            Text(hint.message)
        } actions: {
            Link(hint.linkTitle, destination: hint.link)
                .buttonStyle(PRButtonStyle(.primary))
                .accessibilityIdentifier("key-lines-off")
        }
    }
}

extension PRKeyLines.Item {
    var kindTitle: String {
        switch kind {
        case "risk": "Risk"
        case "decision": "Decision"
        default: "Logic"
        }
    }

    var kindTint: Color {
        kind == "risk" ? .toneBad : .secondary
    }

    var severityTitle: String? {
        switch severity {
        case "blocker": "Blocker"
        case "should_fix": "Should fix"
        case "nit": "Nit"
        case "by_design": "By design"
        default: nil
        }
    }

    var severityTint: Color {
        switch severity {
        case "blocker": .toneBad
        case "should_fix": .toneWaiting
        case "nit": .secondary
        case "by_design": .inkQuiet
        default: .secondary
        }
    }
}

/// A key line's tick: checked off as reviewed, or not yet. The circle a file's viewed mark is (`PRCheckCircle`), a
/// finger's width, first in the line's heading.
struct PRKeyLineCheck: View {
    let isReviewed: Bool
    let toggle: () -> Void
    let identifier: String

    var body: some View {
        Button(action: toggle) {
            PRCheckCircle(isOn: isReviewed)
                .contentTransition(.symbolEffect(.replace))
                // A finger's width at least, and room beside the circle when the text is large.
                .padding(.horizontal, Space.sm)
                .frame(minWidth: PRStyle.rowHeight, minHeight: PRStyle.rowHeight)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Reviewed")
        .accessibilityValue(isReviewed ? "checked" : "not checked")
        .accessibilityIdentifier(identifier)
    }
}

/// Under its line in the diff, while it's the key line being looked at: its kind, Copy and Close on top, why it
/// matters, then Explain, Add to review and Reviewed, so it's commented on and checked off where it's read.
struct PRKeyLineNote: View {
    let item: PRKeyLines.Item
    /// Read in the body, so the note follows a tick made in the list and a comment added to the review.
    let actions: DiffActions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.keyLineContrastOverride) private var contrastOverride

    var body: some View {
        let reviewed = actions.isReviewed(item)
        let style = PRKeyLineReviewedStyle(isReviewed: reviewed, contrast: contrastOverride ?? colorSchemeContrast)
        let added = actions.keyLineDraft.isAdded(item)
        VStack(alignment: .leading, spacing: Space.sm) {
            HStack(spacing: 0) {
                HStack(spacing: Space.xs) {
                    StatusChip(text: item.kindTitle, tint: item.kindTint)
                    if let title = item.severityTitle {
                        StatusChip(text: title, tint: item.severityTint)
                    }
                }
                Spacer(minLength: 0)
                top("Copy", icon: .copy, id: "key-line-note-copy") { Pasteboard.copy(item.why) }
                top("Close", icon: .close, id: "key-line-note-close", action: actions.closeNote)
            }
            Text(item.why)
                .font(.appFootnote)
                .lineSpacing(PRStyle.bodyLineSpacing)
                .frame(maxWidth: .infinity, alignment: .leading)
                .opacity(style.bodyOpacity)
                .transaction(value: reviewed) { transaction in
                    PRKeyLineReviewedStyle.applyTransition(to: &transaction, reduceMotion: reduceMotion)
                }
                .textSelection(.enabled)
                .accessibilityIdentifier("key-line-note")
            if let fix = item.suggestedFix, !fix.isEmpty {
                let fixTint: Color = switch item.severity {
                case "by_design", "nit": .inkQuiet
                default: .toneWaiting
                }
                Label {
                    Text(fix).foregroundStyle(Color.inkQuiet)
                } icon: {
                    Text("Fix:").font(.appCaption2.weight(.semibold)).foregroundStyle(fixTint)
                }
                .labelStyle(.iconText)
                .font(.appCaption)
                .opacity(style.bodyOpacity)
                .accessibilityLabel("Suggested fix: \(fix)")
                .accessibilityIdentifier("key-line-note-fix")
            }
            if let alt = item.alternative, !alt.isEmpty {
                let altText = alt.lowercased() == "none" ? "No simpler alternative found" : alt
                VStack(alignment: .leading, spacing: Space.xs) {
                    Label {
                        Text(altText)
                            .foregroundStyle(Color.inkQuiet)
                    } icon: {
                        Text("Alternative:").font(.appCaption2.weight(.semibold)).foregroundStyle(Color.secondary)
                    }
                    .labelStyle(.iconText)
                    .font(.appCaption)
                    if let why = item.alternativeWhy, !why.isEmpty {
                        Text(why)
                            .font(.appCaption)
                            .foregroundStyle(Color.inkQuiet)
                    }
                }
                .opacity(style.bodyOpacity)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Alternative: \(altText)\(item.alternativeWhy.map { $0.isEmpty ? "" : ". \($0)" } ?? "")")
                .accessibilityIdentifier("key-line-note-alternative")
            }
            // Their words while all fit; then Explain's icon with the others' words; in the largest text their icons
            // alone, words as their labels: there the words broke a few letters to a line ("Ex- plai n", CI's picture,
            // 2026-11-14), and one over the other ran the note down under the stepper.
            ViewThatFits(in: .horizontal) {
                buttons(reviewed, added, explainIcon: false, iconOnly: false)
                buttons(reviewed, added, explainIcon: true, iconOnly: false)
                buttons(reviewed, added, explainIcon: true, iconOnly: true)
            }
        }
        .transaction(value: reviewed) { transaction in
            PRKeyLineReviewedStyle.applyTransition(to: &transaction, reduceMotion: reduceMotion)
        }
        .padding([.leading, .bottom, .trailing], PRStyle.inset)
        .padding(.top, Space.xs)
        .prCard()
    }

    /// A control on the note's top line: its icon, quiet, a finger's width.
    private func top(_ title: String, icon: AppIcon, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon.symbol)
                .labelStyle(.iconOnly)
                .font(.appFootnote)
                .foregroundStyle(.secondary)
                .frame(width: PRStyle.rowHeight, height: PRStyle.rowHeight)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private func buttons(_ reviewed: Bool, _ added: Bool, explainIcon: Bool, iconOnly: Bool) -> some View {
        HStack(spacing: Space.sm) {
            if let explain = actions.explain {
                Button("Explain", systemImage: AppIcon.askAI.symbol) { explain(item) }
                    .buttonStyle(PRButtonStyle(.secondary, iconOnly: explainIcon))
                    .accessibilityIdentifier("key-line-note-explain")
            }
            if actions.keyLineDraft.offers(item) {
                PRKeyLineAddButton(isAdded: added, iconOnly: iconOnly) { actions.keyLineDraft.add(item) }
            }
            Spacer(minLength: 0)
            PRKeyLineReviewedButton(isReviewed: reviewed, iconOnly: iconOnly) { actions.setReviewed(item, !reviewed) }
        }
    }
}

/// A key line's words into the review, in the note: the press opens the line's comment box with the words in it. Its
/// words are "Add to review" before and after; once the review has a pending comment on the line its icon is a tick,
/// and the press shows that comment.
struct PRKeyLineAddButton: View {
    static let title = "Add to review"

    static func icon(isAdded: Bool) -> AppIcon {
        isAdded ? .done : .compose
    }

    static func value(isAdded: Bool) -> String {
        isAdded ? "added" : "not added"
    }

    let isAdded: Bool
    var iconOnly = false
    let add: () -> Void

    var body: some View {
        Button(Self.title, systemImage: Self.icon(isAdded: isAdded).symbol, action: add)
            .buttonStyle(PRButtonStyle(.secondary, iconOnly: iconOnly))
            .contentTransition(.symbolEffect(.replace))
            .accessibilityLabel(Self.title)
            .accessibilityValue(Self.value(isAdded: isAdded))
            .accessibilityIdentifier("key-line-note-add")
    }
}

extension EnvironmentValues {
    /// Internal test/proof override for `colorSchemeContrast` (which is read-only on `EnvironmentValues`).
    @Entry var keyLineContrastOverride: ColorSchemeContrast?
}

/// State-to-style mapping for a key-line note's Reviewed state: when reviewed, the Reviewed button's circle and label
/// turn `Color.toneGood` and fade to `PRStyle.doneOpacity` alongside the note body text in one short `AppMotion.swap`
/// transition (no animation under Reduce Motion), moving nothing. Under Increase Contrast, neither fades below its
/// accessible floor.
@MainActor
struct PRKeyLineReviewedStyle: Equatable {
    enum ButtonTone: Equatable, Sendable {
        case accent
        case done
    }

    /// Accessible opacity floors when Increase Contrast (`colorSchemeContrast == .increased`) is enabled.
    static let increasedContrastBodyOpacity = 0.65
    static let increasedContrastButtonLabelOpacity = 0.80

    let isReviewed: Bool
    let contrast: ColorSchemeContrast
    let buttonSymbol: String
    let buttonTone: ButtonTone
    let buttonLabelOpacity: Double
    let bodyOpacity: Double
    let accessibilityLabel: String
    let accessibilityValue: String

    init(isReviewed: Bool, contrast: ColorSchemeContrast = .standard) {
        let highContrast = contrast == .increased
        self.isReviewed = isReviewed
        self.contrast = contrast
        buttonSymbol = PRCheckCircle.symbol(isOn: isReviewed)
        buttonTone = isReviewed ? .done : .accent
        buttonLabelOpacity = isReviewed
            ? (highContrast ? max(PRStyle.doneOpacity, Self.increasedContrastButtonLabelOpacity) : PRStyle.doneOpacity)
            : 1
        bodyOpacity = isReviewed
            ? (highContrast ? max(PRStyle.doneOpacity, Self.increasedContrastBodyOpacity) : PRStyle.doneOpacity)
            : 1
        accessibilityLabel = PRKeyLineReviewedButton.title
        accessibilityValue = isReviewed ? "checked" : "not checked"
    }

    var buttonColor: Color {
        switch buttonTone {
        case .accent: .accentColor
        case .done: .toneGood
        }
    }

    /// One short fade shared by the note body text and Reviewed button; nil when Reduce Motion is enabled.
    static func transitionAnimation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : AppMotion.swap
    }

    /// Symbol replacement animation is disabled when Reduce Motion is enabled.
    static func usesSymbolReplace(reduceMotion: Bool) -> Bool {
        !reduceMotion
    }

    static func applyTransition(to transaction: inout Transaction, reduceMotion: Bool) {
        transaction.animation = transitionAnimation(reduceMotion: reduceMotion)
        transaction.disablesAnimations = reduceMotion
    }
}

/// A key line's tick with its word, in the note. Its word is "Reviewed" ticked or not; when reviewed, its circle and
/// label turn `Color.toneGood` and fade to `PRStyle.doneOpacity` in place so nothing moves or resizes.
struct PRKeyLineReviewedButton: View {
    static let title = "Reviewed"

    let isReviewed: Bool
    var iconOnly = false
    let toggle: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.keyLineContrastOverride) private var contrastOverride

    var body: some View {
        let style = PRKeyLineReviewedStyle(isReviewed: isReviewed, contrast: contrastOverride ?? colorSchemeContrast)
        Button(action: toggle) {
            Label(Self.title, systemImage: style.buttonSymbol)
                .foregroundStyle(style.buttonColor)
                .opacity(style.buttonLabelOpacity)
                .contentTransition(
                    PRKeyLineReviewedStyle.usesSymbolReplace(reduceMotion: reduceMotion)
                        ? .symbolEffect(.replace) : .identity
                )
                .transaction(value: isReviewed) { transaction in
                    PRKeyLineReviewedStyle.applyTransition(to: &transaction, reduceMotion: reduceMotion)
                }
        }
        .buttonStyle(PRButtonStyle(.secondary, iconOnly: iconOnly))
        .accessibilityLabel(style.accessibilityLabel)
        .accessibilityValue(style.accessibilityValue)
        .accessibilityIdentifier("key-line-note-reviewed")
    }
}
