import PRKitCore
import PRKitDesign
import SwiftUI

extension EnvironmentValues {
    /// Whether a `PrListBlock` is rendered inside a grouped `PRStackGroup` container.
    @Entry var prInStackGroup = false
}

/// Compact position badge on a stacked PR row: `"2 of 4"` inside a grouped stack container, or `"Stack 2 of 4"`
/// with the stack icon when the PR is the only visible member of its stack.
public struct PrStackBadge: View {
    public let stack: PullRequestStack
    public let isGrouped: Bool

    public init(stack: PullRequestStack, isGrouped: Bool) {
        self.stack = stack
        self.isGrouped = isGrouped
    }

    public var body: some View {
        HStack(spacing: Space.xxs) {
            if !isGrouped {
                Image(AppIcon.stack)
                    .font(.appCaption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
            Text(isGrouped ? stack.shortPositionText : stack.badgeText)
                .font(.appCaption2.weight(.semibold).monospacedDigit())
        }
        .foregroundStyle(Color.inkQuiet)
        .padding(.horizontal, ChipStyle.horizontal)
        .padding(.vertical, ChipStyle.vertical)
        .background(Color.groundFill, in: RoundedRectangle(cornerRadius: PRStyle.controlRadius, style: .continuous))
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(stack.badgeText)
        .accessibilityIdentifier("pr-stack-badge-\(stack.position)-of-\(stack.total)")
    }
}

/// Groups 2+ visible pull requests that share a `stack.id` into one cohesive, base-first stack block (full-width on
/// iPhone and iPad; a single card on macOS), with a subtle leading rail and skipped-PR gap indicators when middle PRs
/// of the stack are filtered out or already reviewed.
struct PRStackGroup<RowContent: View>: View {
    let rows: [PullRequestRow]
    let selected: PullRequestRef?
    @ViewBuilder let rowContent: (PullRequestRow) -> RowContent
    @Environment(\.compactViewport) private var compactViewport

    private var total: Int {
        rows.compactMap(\.stack?.total).max() ?? rows.count
    }

    private var headerText: String {
        rows.count < total
            ? "Stack · \(rows.count) of \(total) shown"
            : "Stack · \(total) PRs"
    }

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 0) {
            header
            divider(insetLeading: false)
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                if index > 0 {
                    let skipped = skippedCount(from: rows[index - 1], to: row)
                    if skipped > 0 {
                        skippedGap(count: skipped)
                    } else {
                        divider(insetLeading: true)
                    }
                }
                memberRow(row)
            }
        }
        .environment(\.prInStackGroup, true)
        .overlay(alignment: .leading) {
            Color.line
                .frame(width: PRStyle.stackRailWidth)
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier("pr-stack-group-\(rows.first?.stack?.id ?? "")")

        let shape = RoundedRectangle(cornerRadius: PRStyle.cardRadius, style: .continuous)
        content
            .background(Color.groundCard)
            .clipShape(shape)
            .overlay {
                shape
                    .strokeBorder(Color.line, lineWidth: PRStyle.hairline)
                    .allowsHitTesting(false)
            }
            .padding(.horizontal, compactViewport.usesTightHorizontalChrome ? Space.sm : Space.lg)
    }

    private var header: some View {
        HStack(spacing: Space.xs) {
            Image(AppIcon.stack)
                .font(.appCaption)
                .accessibilityHidden(true)
            Text(headerText)
                .font(.appCaption.monospacedDigit())
        }
        .foregroundStyle(Color.inkQuiet)
        .padding(.horizontal, compactViewport.usesTightHorizontalChrome ? Space.md : Space.lg)
        .padding(.vertical, Space.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("pr-stack-header")
    }

    private func skippedCount(from previous: PullRequestRow, to next: PullRequestRow) -> Int {
        guard let prevPos = previous.stack?.position, let nextPos = next.stack?.position else {
            return 0
        }
        return max(0, nextPos - prevPos - 1)
    }

    private func skippedGap(count: Int) -> some View {
        HStack(spacing: Space.sm) {
            Color.line
                .frame(height: PRStyle.hairline)
            Text(count == 1 ? "1 PR not shown" : "\(count) PRs not shown")
                .font(.appCaption.monospacedDigit())
                .foregroundStyle(Color.inkQuiet)
                .fixedSize()
            Color.line
                .frame(height: PRStyle.hairline)
        }
        .padding(.horizontal, Space.lg)
        .padding(.vertical, Space.xs)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("pr-stack-skipped-\(count)")
    }

    private func divider(insetLeading: Bool) -> some View {
        Color.line
            .frame(height: PRStyle.hairline)
            .padding(.leading, insetLeading ? Space.lg : 0)
    }

    @ViewBuilder private func memberRow(_ row: PullRequestRow) -> some View {
        let ref = PullRequestRef(repo: row.repo, number: row.number)
        let isSelected = selected == ref
        #if os(macOS)
            PRStackMacMemberSurface(isSelected: isSelected) {
                rowContent(row)
            }
        #else
            rowContent(row)
                .selected(isSelected)
        #endif
    }
}

#if os(macOS)
    /// Per-row hover and selection surface inside a macOS `PRStackGroup` card without drawing a nested card border.
    private struct PRStackMacMemberSurface<Content: View>: View {
        let isSelected: Bool
        @ViewBuilder let content: Content
        @State private var isHovered = false

        private var look: PRRowCardLook {
            PRRowCardLook(isHovered: isHovered, isSelected: isSelected)
        }

        var body: some View {
            content
                .environment(\.prRowCard, look)
                .background {
                    PRRowGround(look: look)
                        .overlay(alignment: .leading) {
                            if look.showsMark {
                                Color.accentColor
                                    .frame(width: Space.xs)
                            }
                        }
                }
                .onHover { isHovered = $0 }
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .animation(AppMotion.press, value: isHovered)
                .animation(AppMotion.swap, value: isSelected)
        }
    }
#endif
