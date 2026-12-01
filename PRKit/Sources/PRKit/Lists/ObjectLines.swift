import PRKitCore
import PRKitDesign
import SwiftUI

/// A ticket on one line: Linear's mark, the key, the title in what room is left, then who owns it, where it stands, and
/// a trailing link arrow when openable. Any Linear labels matching Settings → Ticket warning labels appear directly
/// below as compact red warning chips. It is how a ticket looks wherever it supports something else.
public struct TicketLine: View {
    public let ticket: PRListTicket
    /// Whether a ticket Linear hasn't answered for is still being looked up (a list's hub resolves it) and says so. A
    /// PR's page has the Worker's last word: there, unanswered means no Linear to ask, and the line is the key alone.
    public var awaitsLinear = true
    /// Whether an unanswered ticket says why and what to do: the person hasn't connected Linear (`connectLinear`).
    public var asksToConnectLinear = false
    /// Internal: when drawn on `PrListBlock`'s rail, reports the top line's bounds so the rail points to `LinearMark`
    /// even when warning chips expand the row downwards.
    var reportsRailAnchor = false
    @AppStorage(ticketWarningLabelsIn: nil) private var warningLabels
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(ticket: PRListTicket, awaitsLinear: Bool = true, asksToConnectLinear: Bool = false) {
        self.ticket = ticket
        self.awaitsLinear = awaitsLinear
        self.asksToConnectLinear = asksToConnectLinear
    }

    init(ticket: PRListTicket, awaitsLinear: Bool = true, asksToConnectLinear: Bool = false, reportsRailAnchor: Bool) {
        self.ticket = ticket
        self.awaitsLinear = awaitsLinear
        self.asksToConnectLinear = asksToConnectLinear
        self.reportsRailAnchor = reportsRailAnchor
    }

    public static let connectLinearWords = "Connect Linear to see this ticket"

    private var isOpenable: Bool {
        ticket.url.flatMap(PrListLinks.openable) != nil
    }

    private var warnings: [String] {
        ticket.matchingWarningLabels(using: warningLabels)
    }

    public var body: some View {
        let isTappable = isOpenable || (asksToConnectLinear && ticket.found == nil)
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.sm) {
                LinearMark()
                Text(ticket.key)
                    .fontWeight(isTappable ? .semibold : .regular)
                    .foregroundStyle(isTappable ? Color.ink : Color.inkQuiet)
                    .fixedSize()
                if asksToConnectLinear, ticket.found == nil {
                    Text(Self.connectLinearWords)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(AppIcon.drillIn)
                        .font(.appCaption2.weight(.semibold))
                        .foregroundStyle(Color.inkQuiet)
                        .accessibilityHidden(true)
                } else {
                    if let title = ticket.title, dynamicTypeSize < .xxLarge {
                        Text(title)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    // The owner by first name, so the title keeps its room; it gives way after the title, and goes with it
                    // at xxLarge and up.
                    if let assignee = ticket.assignee, ticket.found == true, dynamicTypeSize < .xxLarge {
                        Text(ticket.ownerShortName ?? assignee)
                            .lineLimit(1)
                            .layoutPriority(1)
                            .accessibilityLabel("Assigned to \(assignee)")
                    }
                    if awaitsLinear || ticket.found != nil {
                        HStack(spacing: Space.xs) {
                            Text(ticket.stateText)
                                .fixedSize()
                            LinearStateCircle(ticket: ticket, compact: isOpenable)
                        }
                    }
                    if isOpenable {
                        Image(AppIcon.openExternally)
                            .font(.appCaption2.weight(.semibold))
                            .foregroundStyle(Color.inkQuiet)
                            .accessibilityHidden(true)
                    }
                }
            }
            .anchorPreference(key: TicketLineBounds.self, value: .bounds) { reportsRailAnchor ? [$0] : [] }
            if !warnings.isEmpty {
                TicketWarningChips(ticketKey: ticket.key, warnings: warnings)
                    .padding(.leading, LinearMark.defaultSize + Space.sm)
            }
        }
        .font(.appCaption)
        .foregroundStyle(Color.inkQuiet)
    }
}

/// Compact red warning chips for a ticket's matched warning labels, shared by `TicketLine` and standalone ticket rows.
struct TicketWarningChips: View {
    let ticketKey: String
    let warnings: [String]

    var body: some View {
        FlowLayout(spacing: Space.xs) {
            ForEach(warnings, id: \.self) { label in
                StatusChip(text: label, icon: .ticketWarning, tint: Color.toneBad)
                    .accessibilityIdentifier("pr-ticket-warning-\(ticketKey)-\(label)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pr-ticket-warnings-\(ticketKey)")
    }
}

/// A ticket as a button that opens it: in Linear's app when it is installed, else in a browser sheet over the page, so a
/// look at a ticket never leaves the PR (`PRPlatform.openInItsAppOrHere`). It lifts on hover, shows its ground while
/// pressed, and announces the ticket (including any matched warning labels) plus "Opens in Linear" to VoiceOver. Its
/// own button, apart from the row it is on. Just what it holds when there is no page to open.
public struct TicketLink<Content: View>: View {
    public let ticket: PRListTicket
    /// True inside a standalone card surface (`ObjectReferenceLines`, `isRowHigh`), where hover and press fills stay
    /// flush to the card row instead of bleeding horizontally.
    public var isInCard = false
    @ViewBuilder public let content: Content
    @AppStorage(ticketWarningLabelsIn: nil) private var warningLabels

    public init(ticket: PRListTicket, isInCard: Bool = false, @ViewBuilder content: () -> Content) {
        self.ticket = ticket
        self.isInCard = isInCard
        self.content = content()
    }

    public var body: some View {
        let warnings = ticket.matchingWarningLabels(using: warningLabels)
        if let destination = ticket.url.flatMap(PrListLinks.openable) {
            Button {
                PRPlatform.openInItsAppOrHere(destination)
            } label: {
                content
                    .multilineTextAlignment(.leading)
            }
            .buttonStyle(TicketLinkStyle(isInCard: isInCard))
            .accessibilityLabel(ticket.spokenLine(warningLabels: warnings))
            .accessibilityHint("Opens in Linear")
            .accessibilityIdentifier("pr-ticket-\(ticket.key)")
        } else {
            content
        }
    }
}

/// A tappable object row style: lifts subtly on pointer hover (`Color.groundHover`) and dims on `Color.groundFill`
/// while pressed.
private struct TicketLinkStyle: ButtonStyle {
    var isInCard = false

    func makeBody(configuration: Configuration) -> some View {
        TicketLinkButtonBody(configuration: configuration, isInCard: isInCard)
    }
}

private struct TicketLinkButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let isInCard: Bool
    @State private var isHovered = false

    private var fill: Color {
        if configuration.isPressed {
            return .groundFill
        }
        return isHovered ? .groundHover : .clear
    }

    var body: some View {
        let styled = configuration.label
            .opacity(configuration.isPressed ? PRStyle.pressedOpacity : 1)
            .background {
                if isInCard {
                    Rectangle().fill(fill)
                } else {
                    RoundedRectangle(cornerRadius: PRStyle.controlRadius, style: .continuous)
                        .fill(fill)
                        .padding(.horizontal, -Space.xs)
                }
            }
            .onHover { isHovered = $0 }
            .animation(AppMotion.press, value: configuration.isPressed)
            .animation(AppMotion.press, value: isHovered)
        #if os(macOS)
            styled.pointerStyle(.link)
        #else
            styled
        #endif
    }
}

/// What a ticket Linear wasn't asked about opens instead of Linear: where the person connects Linear. Set by an app
/// whose person can connect Linear and hasn't (PRHub's hosted account); nil everywhere else, and the line is the key.
public struct ConnectLinear: Sendable {
    public let open: @MainActor @Sendable () -> Void

    public init(open: @escaping @MainActor @Sendable () -> Void) {
        self.open = open
    }
}

public extension EnvironmentValues {
    @Entry var connectLinear: ConnectLinear?
}

/// A PR or ticket that something else names, and the page it opens: what a thread's row folds in under it and what a
/// PR's page lists under its title.
public struct ObjectReference: Equatable, Sendable {
    public enum Object: Equatable, Sendable {
        case pullRequest(PRListPullRequest)
        case ticket(PRListTicket)
    }

    public var object: Object
    /// Nil where there is no page to open: a ticket the Worker couldn't ask Linear about.
    public var url: String?

    public init(object: Object, url: String?) {
        self.object = object
        self.url = url
    }

    public init(_ pullRequest: PRListPullRequest) {
        self.init(object: .pullRequest(pullRequest), url: pullRequest.url)
    }

    public init(_ ticket: PRListTicket) {
        self.init(object: .ticket(ticket), url: ticket.url)
    }

    /// A ticket Linear wasn't asked about, on a line with the last word on it (`awaitsLinear` false), where the person
    /// can connect Linear: its line says so and opens that setting.
    func asksToConnectLinear(canConnect: Bool, awaitsLinear: Bool) -> Bool {
        guard canConnect, !awaitsLinear, case let .ticket(ticket) = object else {
            return false
        }
        return ticket.found == nil
    }
}

/// One PR or ticket on its line, drawn as everywhere else. Its whole width opens it: a PR through `openURL`, in the
/// GitHub app when installed, and a ticket as `TicketLink` does.
public struct ObjectReferenceLine: View {
    public let reference: ObjectReference
    public var awaitsLinear = true
    /// Whether the line is a row high (`PRStyle.rowHeight`), the least a finger needs: a PR's page, where its lines
    /// stand on their own. Off where they sit close under something else that is tapped (a thread's row).
    public var isRowHigh = false
    @Environment(\.connectLinear) private var connectLinear

    public init(reference: ObjectReference, awaitsLinear: Bool = true, isRowHigh: Bool = false) {
        self.reference = reference
        self.awaitsLinear = awaitsLinear
        self.isRowHigh = isRowHigh
    }

    /// A ticket the Worker had no Linear to ask about, where the person can connect Linear: the line says so and opens
    /// that setting.
    private var asksToConnectLinear: Bool {
        reference.asksToConnectLinear(canConnect: connectLinear != nil, awaitsLinear: awaitsLinear)
    }

    public var body: some View {
        if asksToConnectLinear, let connectLinear {
            Button {
                connectLinear.open()
            } label: {
                line
            }
            .buttonStyle(TicketLinkStyle(isInCard: isRowHigh))
            .accessibilityHint("Opens Linear in Settings")
            .accessibilityIdentifier("pr-ticket-connect-linear")
        } else if case let .ticket(ticket) = reference.object {
            TicketLink(ticket: ticket, isInCard: isRowHigh) {
                line
            }
        } else {
            PrListLink(url: reference.url) {
                line
            }
        }
    }

    private var line: some View {
        Group {
            switch reference.object {
            case let .pullRequest(pullRequest): PullRequestLine(pullRequest: pullRequest)
            case let .ticket(ticket):
                TicketLine(ticket: ticket, awaitsLinear: awaitsLinear, asksToConnectLinear: asksToConnectLinear)
            }
        }
        .padding(.horizontal, isRowHigh ? PRStyle.inset : 0)
        .padding(.vertical, isRowHigh ? Space.sm : 0)
        .frame(maxWidth: .infinity, minHeight: isRowHigh ? PRStyle.rowHeight : nil, alignment: .leading)
        .contentShape(.rect)
    }
}

/// Several PRs or tickets, one line each, each opening its page: Agent Pager's thread accessory and a PR's tickets.
/// When `isRowHigh` is true (a PR's page), the lines sit inside a tappable card surface with dividers between rows and
/// a red-tinted hairline whenever any ticket carries a configured warning label.
public struct ObjectReferenceLines: View {
    public let references: [ObjectReference]
    public var awaitsLinear = true
    /// Each line a row high, framed in a tappable object card: a finger's height each (`ObjectReferenceLine.isRowHigh`).
    public var isRowHigh = false
    @AppStorage(ticketWarningLabelsIn: nil) private var warningLabels

    public init(references: [ObjectReference], awaitsLinear: Bool = true, isRowHigh: Bool = false) {
        self.references = references
        self.awaitsLinear = awaitsLinear
        self.isRowHigh = isRowHigh
    }

    private var hasWarnings: Bool {
        references.contains { reference in
            if case let .ticket(ticket) = reference.object {
                return !ticket.matchingWarningLabels(using: warningLabels).isEmpty
            }
            return false
        }
    }

    public var body: some View {
        if isRowHigh {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(references.enumerated()), id: \.offset) { index, reference in
                    if index > 0 {
                        Divider()
                    }
                    ObjectReferenceLine(reference: reference, awaitsLinear: awaitsLinear, isRowHigh: true)
                }
            }
            .background(Color.groundCard)
            .clipShape(.rect(cornerRadius: PRStyle.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: PRStyle.cardRadius, style: .continuous)
                    .strokeBorder(
                        hasWarnings ? Color.toneBad.opacity(PRStyle.disabledOpacity) : Color.line,
                        lineWidth: PRStyle.hairline
                    )
            )
        } else {
            VStack(alignment: .leading, spacing: PRStyle.referenceGap) {
                ForEach(Array(references.enumerated()), id: \.offset) { _, reference in
                    ObjectReferenceLine(reference: reference, awaitsLinear: awaitsLinear, isRowHigh: false)
                }
            }
        }
    }
}

/// A PR on one line, for where a block would be too much: the foot of a thread's card. The title gives way, the reference
/// and the state stay, and the state is at the right edge, as on a block.
public struct PullRequestLine: View {
    public let pullRequest: PRListPullRequest
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(pullRequest: PRListPullRequest) {
        self.pullRequest = pullRequest
    }

    public var body: some View {
        HStack(spacing: Space.sm) {
            Text(pullRequest.status.reference)
                .fixedSize()
            if let title = pullRequest.status.title, dynamicTypeSize < .xxLarge {
                Text(title)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            PrStateIcon(state: pullRequest.listState)
        }
        .font(.appCaption)
        .foregroundStyle(Color.secondary)
    }
}
