import PRKitCore
import PRKitDesign
import SwiftUI

/// Cohesive sub-box on a PR list row when the viewer has a standing `CHANGES_REQUESTED` review: clearly separates
/// what you requested, whether review was re-requested afterward, and the AI check's verdict on whether updates
/// addressed those changes.
///
/// Sits on `Color.groundCard` (never `Color.groundFill`) with a `Color.line` hairline and a semantic leading rail so
/// `Color.toneBad` and `Color.toneWaiting` keep WCAG AA contrast in dark mode (DESIGN.md, Colours). Inside a macOS
/// `PRRowCard`, `.blockGround()` lets the card's ground — and its hover/selection lift — show through uniformly.
public struct PrChangeRequestBox: View {
    public let info: PRChangeRequestInfo
    public let now: Date
    public var format = ThreadTimeFormat()

    public init(info: PRChangeRequestInfo, now: Date, format: ThreadTimeFormat = ThreadTimeFormat()) {
        self.info = info
        self.now = now
        self.format = format
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
        VStack(alignment: .leading, spacing: Space.xs) {
            requestedRow
            if info.reRequested {
                reRequestedRow
                if let check = info.check {
                    verdictRow(check)
                }
            } else {
                waitingRow
            }
        }
        .padding(.leading, PRStyle.stackRailWidth + Space.sm)
        .padding(.trailing, Space.sm)
        .padding(.vertical, Space.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .blockGround()
        .overlay(alignment: .leading) {
            railTone
                .frame(width: PRStyle.stackRailWidth)
                .allowsHitTesting(false)
        }
        .clipShape(shape)
        .overlay {
            shape
                .strokeBorder(Color.line, lineWidth: PRStyle.hairline)
                .allowsHitTesting(false)
        }
        .animation(AppMotion.swap, value: info.check)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("pr-change-request-box")
    }

    private var requestedRow: some View {
        let text = info.requestedDate.map { "Requested changes · \(format.ago($0, now: now))" } ?? "Requested changes"
        return Label {
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(AppIcon.reviewChangesRequested)
                .foregroundStyle(Color.toneBad)
        }
        .labelStyle(.iconText)
        .font(.appCaption.weight(.semibold))
        .foregroundStyle(Color.primary)
    }

    private var reRequestedRow: some View {
        let text = info.reRequestedDate.map { "Re-requested · \(format.ago($0, now: now))" } ?? "Re-requested"
        return Label {
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(AppIcon.reviewReRequested)
                .foregroundStyle(Color.toneWaiting)
        }
        .labelStyle(.iconText)
        .font(.appCaption)
        .foregroundStyle(Color.secondary)
    }

    private var waitingRow: some View {
        Label {
            Text("Waiting for updates")
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(AppIcon.waiting)
                .foregroundStyle(Color.inkQuiet)
        }
        .labelStyle(.iconText)
        .font(.appCaption)
        .foregroundStyle(Color.secondary)
    }

    @ViewBuilder private func verdictRow(_ check: PRChangeRequestCheckSummary) -> some View {
        switch check.status {
        case .checking:
            Label {
                Text("Checking updates…")
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(AppIcon.changeRequestChecking)
                    .foregroundStyle(Color.toneWaiting)
            }
            .labelStyle(.iconText)
            .font(.appCaption)
            .foregroundStyle(Color.secondary)
        case .ready:
            if let verdict = check.verdict {
                Label {
                    Text(verdict.label)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(verdict.icon)
                }
                .labelStyle(.iconText)
                .font(.appCaption.weight(.semibold))
                .foregroundStyle(verdict.tone)
            }
        case .failed:
            Label {
                Text(PRChangeRequestVerdict.unclear.label)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(AppIcon.unknown)
            }
            .labelStyle(.iconText)
            .font(.appCaption)
            .foregroundStyle(Color.inkQuiet)
        }
    }

    private var railTone: Color {
        guard info.reRequested else {
            return Color.toneBad
        }
        guard let check = info.check else {
            return Color.toneWaiting
        }
        switch check.status {
        case .checking: return Color.toneWaiting
        case .ready: return check.verdict?.tone ?? Color.toneWaiting
        case .failed: return Color.inkQuiet
        }
    }
}

public extension PRChangeRequestVerdict {
    var icon: AppIcon {
        switch self {
        case .addressed: .ok
        case .partlyFixed: .reviewChanges
        case .notAddressed: .changeRequestNotAddressed
        case .unclear: .unknown
        }
    }

    var tone: Color {
        switch self {
        case .addressed: Color.toneGood
        case .partlyFixed: Color.toneWaiting
        case .notAddressed: Color.toneBad
        case .unclear: Color.toneWaiting
        }
    }
}

public extension PRChangeRequestCheck.ItemStatus {
    var icon: AppIcon {
        switch self {
        case .fixed: .ok
        case .replied: .replied
        case .open: .changeRequestNotAddressed
        case .unclear: .unknown
        }
    }

    var tone: Color {
        switch self {
        case .fixed: Color.toneGood
        case .replied: Color.toneWaiting
        case .open: Color.toneBad
        case .unclear: Color.inkQuiet
        }
    }
}
