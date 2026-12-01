import PRKitCore
import PRKitDesign
import SwiftUI

/// The PR header's labels area: a circular outlined ellipsis button that opens the label picker dropdown popover,
/// regular status chips for non-quick labels, and compact one-tap checkboxes for labels matching Settings → Quick
/// labels.
struct PRHeaderLabels: View {
    let session: PRSession
    let detail: PullRequestDetail
    @AppStorage(quickLabelsIn: nil) private var quickLabels
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isSlop = session.summary?.isSlop == true
        let quickOptions = session.quickLabelOptions(in: detail, rules: quickLabels)
        let regular = session.regularLabels(in: detail, rules: quickLabels)
        let hasRegularChips = isSlop || !regular.isEmpty
        let showsAnything = hasRegularChips || !quickOptions.isEmpty || session.offersLabelEditing

        Group {
            if showsAnything {
                VStack(alignment: .leading, spacing: Space.sm) {
                    if hasRegularChips {
                        HStack(spacing: Space.sm) {
                            if session.offersLabelEditing {
                                PRLabelMenuButton(session: session)
                            }
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: Space.xs) {
                                    if isSlop {
                                        StatusChip(text: "AI trash", tint: Color.toneBad)
                                            .accessibilityIdentifier("pr-ai-slop")
                                    }
                                    ForEach(regular) { label in
                                        StatusChip(
                                            text: label.name,
                                            tint: GitHubLabelColor(hex: label.color)
                                                .readable(dark: colorScheme == .dark).color
                                        )
                                        .accessibilityIdentifier("pr-label-chip-\(label.name)")
                                        .transition(.fold)
                                    }
                                }
                            }
                        }
                        if !quickOptions.isEmpty {
                            quickLabelsRow(quickOptions, includesMenu: false)
                        }
                    } else if !quickOptions.isEmpty {
                        quickLabelsRow(quickOptions, includesMenu: session.offersLabelEditing)
                    } else if session.offersLabelEditing {
                        PRLabelMenuButton(session: session)
                    }

                    if !session.labelEditing.isShowing, let problem = session.labelEditing.problem {
                        Text(problem)
                            .font(.appCaption)
                            .foregroundStyle(Color.toneBad)
                            .accessibilityIdentifier("pr-quick-labels-problem")
                            .transition(.fold)
                    }
                }
            }
        }
        // When Quick Labels are configured, fetch the repo's labels automatically so unchecked matches appear as
        // one-tap checkboxes without opening the ellipsis menu first.
        .task(id: quickLabels) {
            if !quickLabels.isEmpty {
                await session.loadLabels()
            }
        }
        .onChange(of: session.model.network.isOnline) { _, isOnline in
            if isOnline, !quickLabels.isEmpty {
                Task { await session.loadLabels(retry: true) }
            }
        }
    }

    private func quickLabelsRow(_ options: [PRRepoLabels.Label], includesMenu: Bool) -> some View {
        FlowLayout(spacing: Space.xs) {
            if includesMenu {
                PRLabelMenuButton(session: session)
            }
            ForEach(options) { label in
                PRQuickLabelToggle(session: session, label: label)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pr-quick-labels")
    }
}

/// Circular transparent-fill ellipsis button with a visible gray stroke; tapping opens the label picker dropdown.
struct PRLabelMenuButton: View {
    let session: PRSession

    private var isShowingBinding: Binding<Bool> {
        Binding(
            get: { session.labelEditing.isShowing },
            set: { isShowing in
                if isShowing {
                    session.openLabels()
                } else {
                    session.closeLabels()
                }
            }
        )
    }

    var body: some View {
        Button {
            if session.labelEditing.isShowing {
                session.closeLabels()
            } else {
                session.openLabels()
            }
        } label: {
            Label("Labels", systemImage: AppIcon.labelMenu.symbol)
                .labelStyle(.iconOnly)
        }
        .buttonStyle(PRCircleOutlineButtonStyle())
        .accessibilityLabel("Labels")
        .accessibilityIdentifier("pr-labels-edit")
        .popover(isPresented: isShowingBinding, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
            PRLabelsPanel(session: session)
                .frame(width: PanelStyle.labelPopoverWidth, height: PanelStyle.labelPopoverHeight)
                .presentationCompactAdaptation(.popover)
        }
    }
}

/// Transparent circular button with a gray outline (`Color.inkQuiet`) and a generous tap area around it.
private struct PRCircleOutlineButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.appCaption.weight(.semibold))
            .foregroundStyle(Color.inkQuiet)
            .frame(width: PRStyle.labelActionSize, height: PRStyle.labelActionSize)
            .background(Color.clear, in: Circle())
            .overlay(
                Circle()
                    .strokeBorder(Color.inkQuiet, lineWidth: PRStyle.circleStroke)
            )
            .contentShape(Circle().inset(by: -Space.sm))
            .opacity(isEnabled ? (configuration.isPressed ? PRStyle.pressedOpacity : 1) : PRStyle.disabledOpacity)
            .animation(AppMotion.press, value: configuration.isPressed)
    }
}

/// Compact one-tap checkbox for a label matching the user's Quick Labels setting.
struct PRQuickLabelToggle: View {
    let session: PRSession
    let label: PRRepoLabels.Label
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isOn = session.hasLabel(label.name)
        let isSending = session.isSendingLabel(label.name)
        let color = GitHubLabelColor(hex: label.color).readable(dark: colorScheme == .dark).color

        Button {
            session.toggleLabel(label)
        } label: {
            HStack(spacing: Space.xs) {
                Image(isOn ? AppIcon.taskDone : AppIcon.taskOpen)
                    .font(.appCaption)
                    .foregroundStyle(isOn ? color : Color.inkQuiet)
                    .contentTransition(.symbolEffect(.replace))
                Circle()
                    .fill(color)
                    .frame(width: PRStyle.quickLabelDotSize, height: PRStyle.quickLabelDotSize)
                Text(label.name)
                    .font(.appCaption.weight(isOn ? .semibold : .regular))
                    .foregroundStyle(isOn ? Color.ink : Color.inkQuiet)
                    .lineLimit(1)
            }
            .padding(.horizontal, Space.sm)
            .padding(.vertical, Space.xs)
            .frame(minHeight: PRStyle.labelActionSize)
            .background(
                isOn ? color.opacity(PRStyle.toneGroundOpacity) : Color.clear,
                in: .rect(cornerRadius: PRStyle.controlRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: PRStyle.controlRadius, style: .continuous)
                    .strokeBorder(isOn ? color.opacity(PRStyle.disabledOpacity) : Color.line, lineWidth: PRStyle.focusRing)
            )
            .contentShape(.rect.inset(by: -Space.xs))
            .opacity(isSending ? PRStyle.pressedOpacity : 1)
        }
        .buttonStyle(.plain)
        .disabled(!session.canEditLabels || isSending)
        .accessibilityLabel("\(label.name), \(isOn ? "on" : "off")")
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier("pr-quick-label-\(label.name)")
    }
}
