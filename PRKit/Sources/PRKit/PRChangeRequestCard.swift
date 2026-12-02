import PRKitCore
import PRKitDesign
import SwiftUI

/// PR detail card for the viewer's standing change request: shows when changes were requested, whether review was
/// re-requested, the AI verdict on whether updates addressed those requests, a per-point breakdown (code fix vs author
/// reply vs still open), and a manual Recheck button.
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
            if info.reRequested {
                Divider()
                checkBody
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
            timelineLine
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
                let title = checkState == .idle ? "Check updates" : "Recheck"
                Button(title, systemImage: AppIcon.refresh.symbol, action: onRecheck)
                    .buttonStyle(PRButtonStyle(.secondary))
                    .accessibilityIdentifier("pr-change-request-recheck")
            }
        }
    }

    private var timelineLine: some View {
        var parts: [String] = []
        if let requested = info.requestedDate {
            parts.append("Requested \(format.ago(requested, now: now))")
        }
        if info.reRequested {
            parts.append(info.reRequestedDate.map { "Re-requested \($0.relative(to: now, using: format))" } ?? "Re-requested")
        } else {
            parts.append("Waiting for updates from the author")
        }
        return Label {
            Text(parts.joined(separator: " · "))
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(info.reRequested ? AppIcon.reviewReRequested : AppIcon.waiting)
                .foregroundStyle(info.reRequested ? Color.toneWaiting : Color.inkQuiet)
        }
        .labelStyle(.iconText)
        .font(.appCaption)
        .foregroundStyle(Color.secondary)
        .accessibilityIdentifier("pr-change-request-timeline")
    }

    @ViewBuilder private var checkBody: some View {
        switch checkState {
        case .checking:
            checkingBody
        case let .ready(check):
            readyBody(check)
        case let .failed(message):
            failedBody(message)
        case .idle:
            idleBody
        }
    }

    private var checkingBody: some View {
        HStack(alignment: .center, spacing: Space.sm) {
            ProgressView()
                .controlSize(.small)
            Text("Checking whether your requested changes were addressed…")
                .font(.appFootnote)
                .foregroundStyle(Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityIdentifier("pr-change-request-checking")
    }

    private func readyBody(_ check: PRChangeRequestCheck) -> some View {
        VStack(alignment: .leading, spacing: Space.md) {
            verdictHeader(verdict: check.verdict, checkedAt: check.checkedDate)
            if !check.summary.isEmpty {
                Text(check.summary)
                    .font(.appFootnote)
                    .foregroundStyle(Color.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("pr-change-request-summary")
            }
            if !check.items.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: Space.md) {
                    ForEach(Array(check.items.enumerated()), id: \.offset) { index, item in
                        itemRow(item, index: index)
                    }
                }
            }
        }
    }

    private func verdictHeader(verdict: PRChangeRequestVerdict, checkedAt: Date?) -> some View {
        let chip = StatusChip(text: verdict.label, icon: verdict.icon, tint: verdict.tone)
            .accessibilityIdentifier("pr-change-request-verdict")
        let stamp = checkedAt.map { "Checked \(format.ago($0, now: now))" }
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: Space.sm) {
                chip.fixedSize()
                if let stamp {
                    Text(stamp)
                        .font(.appCaption)
                        .foregroundStyle(Color.secondary)
                        .fixedSize()
                }
            }
            VStack(alignment: .leading, spacing: Space.xs) {
                chip
                if let stamp {
                    Text(stamp)
                        .font(.appCaption)
                        .foregroundStyle(Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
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
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("pr-change-request-item-\(index)")
    }

    private func failedBody(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            StatusChip(text: PRChangeRequestVerdict.unclear.label, icon: .unknown, tint: Color.inkQuiet)
                .accessibilityIdentifier("pr-change-request-verdict")
            Text(message)
                .font(.appFootnote)
                .foregroundStyle(Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityIdentifier("pr-change-request-failed")
    }

    @ViewBuilder private var idleBody: some View {
        if let summary = info.check {
            switch summary.status {
            case .checking:
                checkingBody
            case .ready:
                if let verdict = summary.verdict {
                    VStack(alignment: .leading, spacing: Space.sm) {
                        verdictHeader(verdict: verdict, checkedAt: summary.checkedDate)
                        if let text = summary.summary, !text.isEmpty {
                            Text(text)
                                .font(.appFootnote)
                                .foregroundStyle(Color.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            case .failed:
                failedBody(summary.error ?? "Could not determine whether your requested changes were addressed.")
            }
        } else if !offersCheck {
            Text("Enable AI on your Worker to check whether re-requested updates addressed your changes.")
                .font(.appCaption)
                .foregroundStyle(Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private extension Date {
    func relative(to now: Date, using format: ThreadTimeFormat) -> String {
        format.ago(self, now: now)
    }
}
