import PRKitCore
import PRKitDesign
import SwiftUI

/// The viewer's standing review, followed by the latest AI check when review was requested again.
struct PRChangeRequestCard: View {
    let info: PRChangeRequestInfo
    let checkState: PRChangeRequestCheckState
    let offersCheck: Bool
    var now = Date.now
    var format = ThreadTimeFormat()
    let onRecheck: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            header
            if let bar {
                checkBody(bar)
            } else if info.reRequested, !offersCheck {
                Text("Enable AI on your Worker to check whether re-requested updates addressed your changes.")
                    .font(.appCaption)
                    .foregroundStyle(Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(PRStyle.inset)
        .prCard()
        .textSelection(.enabled)
        .animation(AppMotion.swap, value: checkState)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pr-change-request-card")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: Space.sm) {
                    headingLabel
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: Space.sm)
                    actionControl
                        .fixedSize()
                }
                VStack(alignment: .leading, spacing: Space.sm) {
                    headingLabel
                    actionControl
                }
            }
            Divider()
            reviewTimeline
        }
    }

    private var headingLabel: some View {
        Label {
            Text("Your requested changes")
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(AppIcon.reviewChangesRequested)
                .font(.appCaption.weight(.semibold))
                .foregroundStyle(Color.toneBad)
        }
        .labelStyle(.iconText)
        .font(.appSubheadline.weight(.semibold))
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("pr-change-request-heading")
    }

    @ViewBuilder private var actionControl: some View {
        if info.reRequested, offersCheck, info.checkKey != nil {
            if case .checking = checkState {
                ProgressView()
                    .controlSize(.small)
                    .frame(minHeight: PRStyle.controlHeight)
                    .accessibilityLabel("Checking updates")
            } else {
                let title = checkState == .idle && info.check == nil ? "Check updates" : "Recheck"
                Button(title, systemImage: AppIcon.refresh.symbol, action: onRecheck)
                    .buttonStyle(PRButtonStyle(.secondary))
                    .accessibilityIdentifier("pr-change-request-recheck")
            }
        }
    }

    struct ReviewEvent {
        let title: String
        let date: Date?
        let icon: AppIcon
        let tint: Color
    }

    var timeline: [ReviewEvent] {
        var events = [
            ReviewEvent(
                title: "You requested changes", date: info.requestedDate, icon: .checksFail, tint: .toneBad
            ),
        ]
        if info.reRequested {
            events.append(ReviewEvent(
                title: "Review requested again", date: info.reRequestedDate, icon: .reviewReRequested, tint: .toneWaiting
            ))
        }
        return events
    }

    private var reviewTimeline: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            ForEach(timeline, id: \.title) { event in
                datedRow(title: event.title, icon: event.icon, tint: event.tint, date: event.date)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pr-change-request-timeline")
    }

    struct Bar {
        let title: String
        let icon: AppIcon
        let tint: Color
        let date: Date?
        let detail: String?
    }

    var bar: Bar? {
        guard info.reRequested else { return nil }
        let pending = Bar(title: "Check pending", icon: .waiting, tint: .toneWaiting, date: nil, detail: nil)
        switch checkState {
        case .checking:
            return pending
        case let .failed(message):
            return failedBar(message)
        case let .ready(check):
            return readyBar(check.verdict, date: check.checkedDate, detail: check.summary)
        case .idle:
            guard let summary = info.check else { return nil }
            switch summary.status {
            case .checking: return pending
            case .failed: return failedBar(summary.error)
            case .ready:
                return readyBar(summary.verdict ?? .unclear, date: summary.checkedDate, detail: summary.summary)
            }
        }
    }

    private func readyBar(_ verdict: PRChangeRequestVerdict, date: Date?, detail: String?) -> Bar {
        Bar(title: verdict.label, icon: verdict.icon, tint: verdict.tone, date: date, detail: detail)
    }

    private func failedBar(_ message: String?) -> Bar {
        Bar(
            title: "Check failed", icon: .changeRequestNotAddressed, tint: .toneBad, date: nil,
            detail: message ?? "Could not check whether your requested changes were addressed."
        )
    }

    private var points: [PRChangeRequestCheck.Item] {
        guard info.reRequested, case let .ready(check) = checkState else { return [] }
        return check.items
    }

    var fixedCount: String? {
        let items = points
        guard !items.isEmpty else { return nil }
        let fixed = items.count { $0.status == .fixed }
        return "\(fixed) of \(items.count) fixed"
    }

    private func checkBody(_ bar: Bar) -> some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            datedRow(title: bar.title, icon: bar.icon, tint: bar.tint, date: bar.date, isAI: true)
                .padding(Space.sm)
                .background(
                    bar.tint.opacity(PRStyle.toneGroundOpacity),
                    in: .rect(cornerRadius: PRStyle.controlRadius, style: .continuous)
                )
                .accessibilityIdentifier("pr-change-request-verdict")
            if let detail = bar.detail, !detail.isEmpty {
                Text(detail)
                    .font(.appFootnote)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("pr-change-request-summary")
            }
            if let fixedCount {
                Divider()
                pointsHeader(fixedCount)
                ForEach(Array(points.enumerated()), id: \.offset) { index, item in
                    itemRow(item, index: index)
                }
            }
        }
    }

    private func datedRow(
        title: String, icon: AppIcon, tint: Color, date: Date?, isAI: Bool = false
    ) -> some View {
        let age = date.map { format.ago($0, now: now) }
        let stamp = isAI ? (age.map { "AI · \($0)" } ?? "AI") : age
        let label = Label {
            Text(title)
                .font(isAI ? .appFootnote.weight(.semibold) : .appFootnote)
                .foregroundStyle(isAI ? tint : Color.primary)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(icon)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
        }
        .labelStyle(.iconText)
        return row(label, trailing: stamp)
            .accessibilityElement(children: .combine)
    }

    private func pointsHeader(_ count: String) -> some View {
        row(
            Text("Your requested points")
                .font(.appFootnote.weight(.semibold))
                .accessibilityAddTraits(.isHeader),
            trailing: count
        )
    }

    private func row(_ label: some View, trailing: String?) -> some View {
        let value = Text(trailing ?? "")
            .font(.appCaption)
            .foregroundStyle(Color.secondary)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.sm) {
                label.fixedSize()
                Spacer(minLength: Space.sm)
                if trailing != nil {
                    value.fixedSize()
                }
            }
            VStack(alignment: .leading, spacing: Space.xs) {
                label
                if trailing != nil {
                    value
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func itemRow(_ item: PRChangeRequestCheck.Item, index: Int) -> some View {
        let chip = StatusChip(text: item.status.label, icon: item.status.icon, tint: item.status.tone)
        let title = Text(item.point)
            .font(.appFootnote.weight(.semibold))
            .foregroundStyle(Color.primary)
            .fixedSize(horizontal: false, vertical: true)
        return VStack(alignment: .leading, spacing: Space.xxs) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: Space.xs) {
                    title
                    chip
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                    title
                        .frame(maxWidth: .infinity, alignment: .leading)
                    chip.fixedSize()
                }
            }
            if !item.note.isEmpty {
                Text(item.note)
                    .font(.appCaption)
                    .foregroundStyle(Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Space.sm)
        .padding(.leading, Space.xs)
        .overlay(alignment: .leading) {
            Capsule()
                .fill(item.status.tone)
                .frame(width: PRStyle.accentStripeWidth)
                .padding(.vertical, Space.xs)
                .accessibilityHidden(true)
        }
        .overlay {
            RoundedRectangle(cornerRadius: PRStyle.controlRadius, style: .continuous)
                .strokeBorder(Color.line, lineWidth: PRStyle.hairline)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("pr-change-request-item-\(index)")
    }
}
