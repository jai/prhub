import PRKitCore
import PRKitDesign
import SwiftUI

public extension AppStorage where Value == PRQuickLabels {
    /// The device's Quick Labels rules; empty until someone configures them in Settings.
    init(quickLabelsIn store: UserDefaults? = nil) {
        self.init(wrappedValue: .empty, PRQuickLabels.storageKey, store: store)
    }
}

public extension AppStorage where Value == PRSeenLabels {
    /// Labels seen across the user's repos on this device.
    init(seenLabelsIn store: UserDefaults? = nil) {
        self.init(wrappedValue: .empty, PRSeenLabels.storageKey, store: store)
    }
}

/// Settings' "Quick labels": exact label names or prefix rules that turn matching repo labels into one-tap checkboxes
/// directly on every PR's page, plus quick-add from labels seen across the user's repos.
public struct QuickLabelsSection: View {
    @AppStorage(quickLabelsIn: nil) private var quickLabels
    @AppStorage(seenLabelsIn: nil) private var storedSeen
    @Environment(PRsModel.self) private var model: PRsModel?
    @Environment(\.colorScheme) private var colorScheme
    @State private var draft = ""
    @State private var matchKind = PRQuickLabelRule.Match.exact
    @State private var showsAllSeen = false
    @FocusState private var isTyping: Bool

    private static let initialSeenLimit = 16

    public init() {}

    private var seenLabels: [PRSeenLabel] {
        let sampleLabels = (model?.samples?.repoLabels.labels ?? []).map {
            PRSeenLabel(name: $0.name, color: $0.color)
        }
        return storedSeen.merged(with: sampleLabels).labels
    }

    private var draftRule: PRQuickLabelRule? {
        PRQuickLabelRule(match: matchKind, pattern: draft)
    }

    public var body: some View {
        PRPageBlock(
            "Quick labels",
            note: "Labels matching a name or prefix appear as one-tap checkboxes on every PR, without opening the "
                + "label menu."
        ) {
            rulesList
            addControls
            if !seenLabels.isEmpty {
                seenBlock
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("quick-labels-section")
    }

    @ViewBuilder private var rulesList: some View {
        if quickLabels.isEmpty {
            Text("No quick labels yet. Add a label name, a prefix like bot:, or pick from seen labels below.")
                .font(.appCaption)
                .foregroundStyle(Color.inkQuiet)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("quick-labels-empty")
        } else {
            VStack(alignment: .leading, spacing: Space.xs) {
                ForEach(quickLabels.rules) { rule in
                    ruleRow(rule)
                }
            }
            Divider()
        }
    }

    private func ruleRow(_ rule: PRQuickLabelRule) -> some View {
        HStack(spacing: Space.sm) {
            ruleMarker(rule)
            Text(rule.displayText)
                .font(.appFootnote.weight(.semibold))
                .foregroundStyle(Color.ink)
                .lineLimit(1)
            if rule.match == .prefix {
                Text("Prefix")
                    .font(.appCaption2.weight(.semibold))
                    .foregroundStyle(Color.inkQuiet)
                    .padding(.horizontal, Space.xs)
                    .padding(.vertical, Space.xxs)
                    .background(Color.groundFill, in: .rect(cornerRadius: PRStyle.controlRadius, style: .continuous))
            }
            Spacer(minLength: 0)
            Button {
                withAnimation(AppMotion.fold) { quickLabels = quickLabels.removing(rule) }
            } label: {
                Label("Remove \(rule.displayText)", systemImage: AppIcon.close.symbol)
                    .labelStyle(.iconOnly)
                    .font(.appCaption)
                    .foregroundStyle(Color.inkQuiet)
                    .frame(width: PRStyle.controlHeight, height: PRStyle.controlHeight)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("quick-label-remove-\(rule.id)")
        }
        .frame(minHeight: PRStyle.controlHeight)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("quick-label-rule-\(rule.id)")
    }

    @ViewBuilder private func ruleMarker(_ rule: PRQuickLabelRule) -> some View {
        if rule.match == .exact, let hex = seenColor(for: rule.pattern) {
            Circle()
                .fill(GitHubLabelColor(hex: hex).readable(dark: colorScheme == .dark).color)
                .frame(width: PRStyle.quickLabelDotSize, height: PRStyle.quickLabelDotSize)
        } else {
            Image(AppIcon.labels)
                .font(.appCaption)
                .foregroundStyle(Color.inkQuiet)
        }
    }

    private func seenColor(for name: String) -> String? {
        let hex = seenLabels.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.color
        return hex?.isEmpty == false ? hex : nil
    }

    private var addControls: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            Picker("Match", selection: $matchKind) {
                ForEach(PRQuickLabelRule.Match.allCases) { kind in
                    Text(kind.title).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier("quick-label-match-kind")
            HStack(spacing: Space.sm) {
                TextField(
                    matchKind == .exact ? "Label name (e.g. auto-merge)" : "Prefix (e.g. bot:)",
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
                    .accessibilityIdentifier("quick-label-input")
                Button("Add", action: addDraft)
                    .buttonStyle(PRButtonStyle(.secondary))
                    .disabled(draftRule == nil)
                    .accessibilityIdentifier("quick-label-add")
            }
        }
    }

    private var seenBlock: some View {
        let visible = showsAllSeen ? seenLabels : Array(seenLabels.prefix(Self.initialSeenLimit))
        return VStack(alignment: .leading, spacing: Space.sm) {
            Text("Seen in your repos")
                .font(.appCaption.weight(.semibold))
                .foregroundStyle(Color.inkQuiet)
            FlowLayout(spacing: Space.xs) {
                ForEach(visible) { label in
                    seenChip(label)
                }
            }
            if !showsAllSeen, seenLabels.count > Self.initialSeenLimit {
                Button("Show all \(seenLabels.count) labels") {
                    withAnimation(AppMotion.fold) { showsAllSeen = true }
                }
                .buttonStyle(PRButtonStyle(.plain))
                .accessibilityIdentifier("quick-labels-show-all")
            }
        }
    }

    private func seenChip(_ label: PRSeenLabel) -> some View {
        let exact = quickLabels.exactRule(for: label.name) != nil
        let matched = quickLabels.matches(label.name)
        let color = GitHubLabelColor(hex: label.color).readable(dark: colorScheme == .dark).color
        return Button {
            isTyping = false
            guard exact || !matched else {
                return
            }
            withAnimation(AppMotion.fold) { quickLabels = quickLabels.togglingExact(label.name) }
        } label: {
            HStack(spacing: Space.xs) {
                Image(matched ? AppIcon.done : AppIcon.add)
                    .font(.appCaption2.weight(.semibold))
                    .foregroundStyle(matched ? color : Color.inkQuiet)
                Circle()
                    .fill(color)
                    .frame(width: PRStyle.quickLabelDotSize, height: PRStyle.quickLabelDotSize)
                Text(label.name)
                    .font(.appCaption.weight(matched ? .semibold : .regular))
                    .foregroundStyle(matched ? Color.ink : Color.inkQuiet)
                    .lineLimit(1)
            }
            .padding(.horizontal, Space.sm)
            .padding(.vertical, Space.xs)
            .background(
                matched ? color.opacity(PRStyle.toneGroundOpacity) : Color.groundFill,
                in: .rect(cornerRadius: PRStyle.controlRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: PRStyle.controlRadius, style: .continuous)
                    .strokeBorder(matched ? color.opacity(PRStyle.disabledOpacity) : Color.line, lineWidth: PRStyle.hairline)
            )
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(label.name), \(matched ? "quick label" : "add quick label")")
        .accessibilityAddTraits(matched ? .isSelected : [])
        .accessibilityIdentifier("quick-label-seen-\(label.name)")
    }

    private func addDraft() {
        guard let rule = draftRule else {
            return
        }
        isTyping = false
        withAnimation(AppMotion.fold) {
            quickLabels = quickLabels.adding(rule)
            draft = ""
        }
    }
}
