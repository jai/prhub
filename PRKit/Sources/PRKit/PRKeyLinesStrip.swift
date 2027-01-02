import PRKitCore
import PRKitDesign
import SwiftUI

/// The key lines, pinned over the diff (DESIGN.md, A key line): a pill for each in the diff's order, with its line
/// number, its file's name and its kind, or its severity where the answer has one; a tap on a pill shows that line and
/// its note. How many are reviewed sits at the end. Its words are ink, 4.5:1 or more on its ground: the accent marks
/// only what is not words, the square and the ring. A reviewed line's words fade, as they do in Key lines, and the one
/// being looked at is ringed in the accent and scrolled into view.
struct PRKeyLinesStrip: View {
    let items: [PRKeyLines.Item]
    /// The key line whose note is open.
    let selected: String?
    let isReviewed: (PRKeyLines.Item) -> Bool
    let show: (PRKeyLines.Item) -> Void
    /// A key line's severity as the answer sends it (`blocker`, `should_fix`, `nit`, `by_design`): nil where the answer
    /// has none, and the pill says its kind. An older or newer answer's other word is read as none.
    var severity: (PRKeyLines.Item) -> String? = { _ in nil }
    /// Room for the heading and the count's words: on a phone the pills take the width.
    var isRegularWidth = true
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let reviewed = items.filter(isReviewed).count
        HStack(spacing: Space.sm) {
            if isRegularWidth {
                heading
            }
            ScrollViewReader { scroller in
                ScrollView(.horizontal) {
                    HStack(spacing: Space.sm) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { place, item in
                            pill(item, place: place)
                                .id(item.id)
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .onAppear {
                    // A strip made with a note already open: a text size back from an accessibility size, a new host.
                    if let selected {
                        scroller.scrollTo(selected, anchor: .center)
                    }
                }
                .onChange(of: selected) { _, id in
                    guard let id else {
                        return
                    }
                    // After this update, never inside it: an animated scroll started here ran the page again with the
                    // rows it had, and the Mac's table took them back, so a shown note went and a scroll was undone
                    // (test-ui-mac, jai/prhub#214).
                    Task { @MainActor in
                        withAnimation(reduceMotion ? nil : AppMotion.fold) { scroller.scrollTo(id, anchor: .center) }
                    }
                }
            }
            Text(verbatim: isRegularWidth
                ? Self.reviewedWords(reviewed, of: items.count) : "\(reviewed)/\(items.count)")
                .font(.appCaption.monospacedDigit())
                .foregroundStyle(Color.ink)
                .lineLimit(1)
                .fixedSize()
                .contentTransition(.numericText())
                .accessibilityLabel(Self.reviewedWords(reviewed, of: items.count))
                .accessibilityIdentifier("key-lines-strip-reviewed")
        }
        .padding(.horizontal, PRStyle.inset)
        .frame(minHeight: PRStyle.rowHeight)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Key lines")
        .accessibilityIdentifier("key-lines-strip")
    }

    private var heading: some View {
        HStack(spacing: Space.xs) {
            // A small number cell, square as the diff's is.
            Rectangle()
                .fill(Self.accent)
                .frame(width: Space.sm, height: Space.sm)
            Text("Key lines")
                .font(.appFootnote.weight(.semibold))
                .foregroundStyle(Color.ink)
        }
        .fixedSize()
        .accessibilityHidden(true)
    }

    private func pill(_ item: PRKeyLines.Item, place: Int) -> some View {
        let isReviewed = isReviewed(item)
        let isSelected = item.id == selected
        let severity = severity(item)
        // A reviewed pill's words fade as Key lines' do, to the Increase Contrast floor there; its capsule and ring stay.
        let fade = PRKeyLineReviewedStyle(isReviewed: isReviewed, contrast: contrast).bodyOpacity
        return Button { show(item) } label: {
            HStack(spacing: Space.xs) {
                Text(verbatim: "\(item.line)")
                    .font(.appFootnote.weight(.semibold).monospacedDigit())
                Text(verbatim: DiffStyle.splitPath(item.path).fileName)
                    .font(.appFootnote)
                Text(verbatim: "· \(Self.tag(item, severity: severity))")
                    .font(.appFootnote)
            }
            .foregroundStyle(Color.ink)
            .opacity(fade)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, Space.md)
            .frame(minHeight: PRStyle.controlHeight)
            .background(isSelected ? Self.accent.opacity(PRStyle.toneGroundOpacity) : .clear, in: .capsule)
            .overlay {
                Capsule()
                    .strokeBorder(isSelected ? Self.accent : Color.line, lineWidth: isSelected ? PRStyle.circleStroke : 1)
            }
            // A finger's height to tap, though the pill is drawn smaller.
            .frame(minHeight: PRStyle.rowHeight)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Self.spokenLabel(item, place: place, count: items.count, severity: severity))
        .accessibilityValue(isReviewed ? "reviewed" : "not reviewed")
        .accessibilityHint("Shows the line in the diff")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("key-lines-strip-\(item.id)")
    }

    /// The key lines' accent, for their marks that are not words (`DiffStyle.keyLineMark`).
    static var accent: Color {
        Color(platform: DiffStyle.keyLineMark)
    }
}

extension PRKeyLinesStrip {
    /// Whether the strip is shown at `textSize`. At an accessibility text size it steps aside unless the width and the
    /// height are both regular. At compact width (a phone, or an iPad in Slide Over or a narrow split) a pill is wider
    /// than half the window. At compact height (a phone on its side, a Plus or Pro Max too) there is even less room. In
    /// either, the bars, the pinned header, the stepper and the review's bar leave the code a band a few lines tall,
    /// which the strip took (PRKitDiffSidewaysUITests: no line to drag, and a jumped-to note ran onto the stepper). The
    /// stepper and the Key lines list still reach every key line.
    static func isShown(_ textSize: DynamicTypeSize, _ isRegularWidth: Bool, _ isRegularHeight: Bool) -> Bool {
        !textSize.isAccessibilitySize || (isRegularWidth && isRegularHeight)
    }

    /// A severity's words, from the four the answer sends; nil for none or one this build doesn't know.
    static func severityTitle(_ severity: String?) -> String? {
        switch severity {
        case "blocker": "Blocker"
        case "should_fix": "Should fix"
        case "nit": "Nit"
        case "by_design": "By design"
        default: nil
        }
    }

    /// After the file's name: the severity's words, or the kind without one.
    static func tag(_ item: PRKeyLines.Item, severity: String?) -> String {
        severityTitle(severity) ?? item.kindTitle
    }

    /// What VoiceOver says for a pill: where it is among the key lines, its file and line, its kind, then its
    /// severity. Whether it is reviewed is its value.
    static func spokenLabel(_ item: PRKeyLines.Item, place: Int, count: Int, severity: String?) -> String {
        let file = DiffStyle.splitPath(item.path).fileName
        let side = item.side == PRDiffSide.left.rawValue ? "old line" : "line"
        var words = "Key line \(place + 1) of \(count), \(file) \(side) \(item.line), \(item.kindTitle)"
        if let title = severityTitle(severity) {
            words += ", \(title.lowercased())"
        }
        return words
    }

    static func reviewedWords(_ reviewed: Int, of count: Int) -> String {
        "\(reviewed) of \(count) reviewed"
    }
}

extension View {
    /// The thin accent bar down a key line's note, at its row's leading edge: out through the row's `inset` to the
    /// edge and over its top and foot, so it runs on from the line's number cell above (DESIGN.md, A key line).
    func keyLineEdge(inset: CGFloat) -> some View {
        background(alignment: .leading) {
            Rectangle()
                .fill(PRKeyLinesStrip.accent)
                .frame(width: DiffStyle.keyLineEdgeWidth)
                .padding(.vertical, -inset)
                .offset(x: -inset)
                .accessibilityHidden(true)
        }
    }
}
