import PRKitCore
import PRKitDesign
import SwiftUI

public extension AppStorage where Value == PRTicketWarningLabels {
    /// The device's Ticket Warning Labels rules; empty until someone configures them in Settings.
    init(ticketWarningLabelsIn store: UserDefaults? = nil) {
        self.init(wrappedValue: .empty, PRTicketWarningLabels.storageKey, store: store)
    }
}

public extension AppStorage where Value == PRSeenTicketLabels {
    /// Linear ticket labels observed on this device.
    init(seenTicketLabelsIn store: UserDefaults? = nil) {
        self.init(wrappedValue: .empty, PRSeenTicketLabels.storageKey, store: store)
    }
}

/// Settings' "Ticket warning labels": contains or exact label rules that flag matching Linear tickets with a compact
/// red warning chip on PR rows and PR pages, plus quick-add from labels observed on the user's tickets.
public struct TicketWarningLabelsSection: View {
    @AppStorage(ticketWarningLabelsIn: nil) private var warningLabels
    @AppStorage(seenTicketLabelsIn: nil) private var storedSeen
    @Environment(PRsModel.self) private var model: PRsModel?
    @State private var draft = ""
    @State private var matchKind = PRTicketWarningRule.Match.contains
    @State private var showsAllSeen = false
    @FocusState private var isTyping: Bool

    private static let initialSeenLimit = 16

    public init() {}

    private var seenLabels: [String] {
        let sampleLabels = (model?.samples?.rows ?? []).flatMap { row in
            ((row.tickets ?? []) + (row.ticket.map { [$0] } ?? [])).flatMap(\.labels)
        }
        return storedSeen.merged(with: sampleLabels).labels
    }

    private var draftRule: PRTicketWarningRule? {
        PRTicketWarningRule(match: matchKind, pattern: draft)
    }

    public var body: some View {
        PRPageBlock(
            "Ticket warning labels",
            note: "Linear tickets carrying a matching label are flagged with a red warning chip on PR rows and PR pages."
        ) {
            rulesList
            addControls
            if !seenLabels.isEmpty {
                seenBlock
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ticket-warning-labels-section")
    }

    @ViewBuilder private var rulesList: some View {
        if warningLabels.isEmpty {
            Text("No ticket warning labels yet. Add a word like not-ready, or pick from seen ticket labels below.")
                .font(.appCaption)
                .foregroundStyle(Color.inkQuiet)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("ticket-warning-labels-empty")
        } else {
            VStack(alignment: .leading, spacing: Space.xs) {
                ForEach(warningLabels.rules) { rule in
                    ruleRow(rule)
                }
            }
            Divider()
        }
    }

    private func ruleRow(_ rule: PRTicketWarningRule) -> some View {
        HStack(spacing: Space.sm) {
            Image(AppIcon.ticketWarning)
                .font(.appCaption)
                .foregroundStyle(Color.toneBad)
                .accessibilityHidden(true)
            Text(rule.displayText)
                .font(.appFootnote.weight(.semibold))
                .foregroundStyle(Color.ink)
                .lineLimit(1)
            if rule.match == .exact {
                Text("Exact")
                    .font(.appCaption2.weight(.semibold))
                    .foregroundStyle(Color.inkQuiet)
                    .padding(.horizontal, Space.xs)
                    .padding(.vertical, Space.xxs)
                    .background(Color.groundFill, in: .rect(cornerRadius: PRStyle.controlRadius, style: .continuous))
            }
            Spacer(minLength: 0)
            Button {
                withAnimation(AppMotion.fold) { warningLabels = warningLabels.removing(rule) }
            } label: {
                Label("Remove \(rule.displayText)", systemImage: AppIcon.close.symbol)
                    .labelStyle(.iconOnly)
                    .font(.appCaption)
                    .foregroundStyle(Color.inkQuiet)
                    .frame(width: PRStyle.controlHeight, height: PRStyle.controlHeight)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("ticket-warning-remove-\(rule.id)")
        }
        .frame(minHeight: PRStyle.controlHeight)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ticket-warning-rule-\(rule.id)")
    }

    private var addControls: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            Picker("Match", selection: $matchKind) {
                ForEach(PRTicketWarningRule.Match.allCases) { kind in
                    Text(kind.title).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier("ticket-warning-match-kind")
            HStack(spacing: Space.sm) {
                TextField(
                    matchKind == .contains ? "Contains (e.g. not-ready)" : "Exact label (e.g. blocked)",
                    text: $draft
                )
                .font(.appFootnote)
                .autocorrectionDisabled()
                #if os(iOS)
                    .textInputAutocapitalization(.never)
                #endif
                    .focused($isTyping)
                    .prField(isFocused: isTyping)
                    .onSubmit(addDraft)
                    .accessibilityIdentifier("ticket-warning-input")
                Button("Add", action: addDraft)
                    .buttonStyle(PRButtonStyle(.secondary))
                    .disabled(draftRule == nil)
                    .accessibilityIdentifier("ticket-warning-add")
            }
        }
    }

    private var seenBlock: some View {
        let visible = showsAllSeen ? seenLabels : Array(seenLabels.prefix(Self.initialSeenLimit))
        return VStack(alignment: .leading, spacing: Space.sm) {
            Text("Seen on your tickets")
                .font(.appCaption.weight(.semibold))
                .foregroundStyle(Color.inkQuiet)
            FlowLayout(spacing: Space.xs) {
                ForEach(visible, id: \.self) { label in
                    seenChip(label)
                }
            }
            if !showsAllSeen, seenLabels.count > Self.initialSeenLimit {
                Button("Show all \(seenLabels.count) labels") {
                    withAnimation(AppMotion.fold) { showsAllSeen = true }
                }
                .buttonStyle(PRButtonStyle(.plain))
                .accessibilityIdentifier("ticket-warning-show-all")
            }
        }
    }

    private func seenChip(_ label: String) -> some View {
        let exact = warningLabels.exactRule(for: label) != nil
        let matched = warningLabels.matches(label)
        return Button {
            isTyping = false
            guard exact || !matched else {
                return
            }
            withAnimation(AppMotion.fold) { warningLabels = warningLabels.togglingExact(label) }
        } label: {
            HStack(spacing: Space.xs) {
                Image(matched ? AppIcon.ticketWarning : AppIcon.add)
                    .font(.appCaption2.weight(.semibold))
                    .foregroundStyle(matched ? Color.toneBad : Color.inkQuiet)
                Text(label)
                    .font(.appCaption.weight(matched ? .semibold : .regular))
                    .foregroundStyle(matched ? Color.toneBad : Color.inkQuiet)
                    .lineLimit(1)
            }
            .padding(.horizontal, Space.sm)
            .padding(.vertical, Space.xs)
            .background(
                matched ? Color.toneBad.opacity(PRStyle.toneGroundOpacity) : Color.groundFill,
                in: .rect(cornerRadius: PRStyle.controlRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: PRStyle.controlRadius, style: .continuous)
                    .strokeBorder(
                        matched ? Color.toneBad.opacity(PRStyle.disabledOpacity) : Color.line,
                        lineWidth: PRStyle.hairline
                    )
            )
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(label), \(matched ? "warning label" : "add warning label")")
        .accessibilityAddTraits(matched ? .isSelected : [])
        .accessibilityIdentifier("ticket-warning-seen-\(label)")
    }

    private func addDraft() {
        guard let rule = draftRule else {
            return
        }
        isTyping = false
        withAnimation(AppMotion.fold) {
            warningLabels = warningLabels.adding(rule)
            draft = ""
        }
    }
}
