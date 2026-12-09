import PRKitCore
import PRKitDesign
import SwiftUI

/// Thumb-zone primary triage bar anchored at the foot of a PR's page on compact foldable outer displays
/// (gated by `HandednessPolicy.showsThumbTriageBar`). Aligns controls to the user's chosen `Handedness` edge
/// (trailing for right-handed, leading for left-handed) and adapts cleanly beside vertical toolbar rails
/// without overflowing.
struct PRThumbTriageBar: View {
    let session: PRSession
    let detail: PullRequestDetail
    let onReviewChanges: () -> Void
    let onApprove: () -> Void
    let onNextPR: (() -> Void)?
    @Environment(\.handedness) private var handedness
    @Environment(\.duoVerticalToolbarEdge) private var verticalToolbarEdge
    @Environment(\.compactViewport) private var compactViewport
    #if os(iOS)
        @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    @State private var isConfirmingMerge = false
    @State private var barWidth: CGFloat = 0

    private enum LabelMode {
        case all
        case primaryOnly
        case reviewOnly
        case iconsOnly
    }

    private var liveDetail: PullRequestDetail {
        session.content?.detail ?? detail
    }

    private var canMerge: Bool {
        liveDetail.isReadyToMerge && !session.isMerged
    }

    private var isCompactRail: Bool {
        #if os(iOS)
            HandednessPolicy.usesCompactRailLayout(
                isCompactWidth: sizeClass == .compact,
                verticalToolbarEdge: verticalToolbarEdge
            )
        #else
            false
        #endif
    }

    private var isTightHorizontal: Bool {
        compactViewport.usesTightHorizontalChrome
            || (barWidth > 0 && PRLayoutGeometry.isTightHorizontalWidth(barWidth))
    }

    private var isShortVertical: Bool {
        compactViewport.isShortVertical
    }

    private var availableActions: [PRTriageActionKind] {
        var actions: [PRTriageActionKind] = [.reviewChanges]
        if canMerge {
            actions.append(.merge)
        }
        if !liveDetail.isAuthor {
            actions.append(.approve)
        }
        if session.offersAsk {
            actions.append(.askAI)
        }
        if onNextPR != nil {
            actions.append(.nextPR)
        }
        return actions
    }

    var body: some View {
        let ordered = HandednessPolicy.triageActionOrder(for: handedness, available: availableActions)
        ViewThatFits(in: .horizontal) {
            if !isCompactRail, !isTightHorizontal {
                alignedRow(ordered, labelMode: .all, compactInset: false)
            }
            alignedRow(ordered, labelMode: .primaryOnly, compactInset: isTightHorizontal)
            alignedRow(ordered, labelMode: .reviewOnly, compactInset: isTightHorizontal)
            alignedRow(ordered, labelMode: .iconsOnly, compactInset: false)
            alignedRow(ordered, labelMode: .iconsOnly, compactInset: true)
        }
        .padding(.horizontal, isTightHorizontal ? Space.sm : Space.md)
        .padding(.vertical, isShortVertical ? Space.xs : Space.sm)
        .background(Color.groundCard)
        .overlay(alignment: .top) { Divider() }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if barWidth != width {
                barWidth = width
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Quick PR triage")
        .accessibilityValue(handedness.rawValue)
        .accessibilityIdentifier("pr-thumb-triage-bar")
        .confirmationDialog("Merge this PR?", isPresented: $isConfirmingMerge, titleVisibility: .visible) {
            Button(liveDetail.mergeActionTitle) { Task { await session.merge() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(session.title)
        }
    }

    /// Explicit slots instead of `ForEach` inside `ViewThatFits` so SwiftUI never invokes a main-actor `ForEach`
    /// closure off the main actor during horizontal fitting.
    private func alignedRow(
        _ actions: [PRTriageActionKind],
        labelMode: LabelMode,
        compactInset: Bool
    ) -> some View {
        HStack(spacing: isTightHorizontal || compactInset ? Space.xs : Space.sm) {
            if handedness == .right {
                Spacer(minLength: 0)
            }
            slot(actions, at: 0, labelMode: labelMode, compactInset: compactInset)
            slot(actions, at: 1, labelMode: labelMode, compactInset: compactInset)
            slot(actions, at: 2, labelMode: labelMode, compactInset: compactInset)
            slot(actions, at: 3, labelMode: labelMode, compactInset: compactInset)
            slot(actions, at: 4, labelMode: labelMode, compactInset: compactInset)
            if handedness == .left {
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func slot(
        _ actions: [PRTriageActionKind],
        at index: Int,
        labelMode: LabelMode,
        compactInset: Bool
    ) -> some View {
        if actions.indices.contains(index) {
            triageButton(actions[index], labelMode: labelMode, compactInset: compactInset)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private func showsWords(for kind: PRTriageActionKind, in labelMode: LabelMode) -> Bool {
        switch labelMode {
        case .all: true
        case .primaryOnly: kind == .reviewChanges || kind == .merge || kind == .approve
        case .reviewOnly: kind == .reviewChanges
        case .iconsOnly: false
        }
    }

    private func buttonInset(for showsWords: Bool, compactInset: Bool) -> CGFloat {
        if compactInset {
            return showsWords ? Space.sm : PRStyle.barButtonInset
        }
        return isTightHorizontal ? Space.sm : PRStyle.inset
    }

    @ViewBuilder
    private func triageButton(
        _ kind: PRTriageActionKind,
        labelMode: LabelMode,
        compactInset: Bool
    ) -> some View {
        let words = showsWords(for: kind, in: labelMode)
        let inset = buttonInset(for: words, compactInset: compactInset)
        switch kind {
        case .reviewChanges:
            Button(action: onReviewChanges) {
                Label("Review", systemImage: AppIcon.reviewChanges.symbol)
                    .lineLimit(1)
            }
            .buttonStyle(PRButtonStyle(.primary, inset: inset, iconOnly: !words))
            .accessibilityLabel("Review changes")
            .accessibilityIdentifier("pr-triage-review-changes")
        case .merge:
            Button {
                isConfirmingMerge = true
            } label: {
                Label("Merge", systemImage: AppIcon.merged.symbol)
                    .lineLimit(1)
            }
            .buttonStyle(PRButtonStyle(.tinted, inset: inset, iconOnly: !words))
            .tint(Color.toneGood)
            .accessibilityLabel(liveDetail.mergeActionTitle)
            .accessibilityIdentifier("pr-triage-merge")
        case .approve:
            let isApproved = session.yourReview == .approved
            Button(action: onApprove) {
                Label(isApproved ? "Approved" : "Approve", systemImage: AppIcon.reviewApproved.symbol)
                    .lineLimit(1)
            }
            .buttonStyle(PRButtonStyle(isApproved ? .chosen : .tinted, inset: inset, iconOnly: !words))
            .tint(Color.toneGood)
            .accessibilityLabel(isApproved ? "Approved" : "Approve")
            .accessibilityAddTraits(isApproved ? .isSelected : [])
            .accessibilityIdentifier("pr-triage-approve")
        case .askAI:
            Button {
                session.openAsk()
            } label: {
                Label("Ask AI", systemImage: AppIcon.awaitingReply.symbol)
                    .lineLimit(1)
            }
            .buttonStyle(PRButtonStyle(.neutral, inset: inset, iconOnly: !words))
            .accessibilityLabel("Ask AI")
            .accessibilityIdentifier("pr-triage-ask")
        case .nextPR:
            Button {
                onNextPR?()
            } label: {
                Label("Next PR", systemImage: AppIcon.nextPullRequest.symbol)
                    .lineLimit(1)
            }
            .buttonStyle(PRButtonStyle(.neutral, inset: inset, iconOnly: !words))
            .accessibilityLabel("Next PR")
            .accessibilityIdentifier("pr-triage-next-pr")
        }
    }
}
