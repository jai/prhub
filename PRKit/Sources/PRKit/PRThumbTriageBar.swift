import PRKitCore
import PRKitDesign
import SwiftUI

/// Thumb-zone primary triage bar anchored at the foot of a PR's page.
/// Aligns controls to the user's chosen `Handedness` edge (trailing for right-handed, leading for left-handed)
/// and adapts cleanly across compact folded displays, iPhone Duo vertical toolbar rails, unfolded split view,
/// iPad, and macOS without overflowing.
struct PRThumbTriageBar: View {
    let session: PRSession
    let detail: PullRequestDetail
    let onReviewChanges: () -> Void
    let onApprove: () -> Void
    let onNextPR: (() -> Void)?
    @Environment(\.handedness) private var handedness
    @Environment(\.duoVerticalToolbarEdge) private var verticalToolbarEdge
    #if os(iOS)
        @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    @State private var isConfirmingMerge = false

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
            if !isCompactRail {
                alignedRow(ordered, primaryWords: true, secondaryWords: true)
            }
            alignedRow(ordered, primaryWords: true, secondaryWords: false)
            alignedRow(ordered, primaryWords: false, secondaryWords: false)
        }
        .padding(.horizontal, Space.md)
        .padding(.vertical, Space.sm)
        .background(Color.groundCard)
        .overlay(alignment: .top) { Divider() }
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
        primaryWords: Bool,
        secondaryWords: Bool
    ) -> some View {
        HStack(spacing: Space.sm) {
            if handedness == .right {
                Spacer(minLength: 0)
            }
            slot(actions, at: 0, primaryWords: primaryWords, secondaryWords: secondaryWords)
            slot(actions, at: 1, primaryWords: primaryWords, secondaryWords: secondaryWords)
            slot(actions, at: 2, primaryWords: primaryWords, secondaryWords: secondaryWords)
            slot(actions, at: 3, primaryWords: primaryWords, secondaryWords: secondaryWords)
            slot(actions, at: 4, primaryWords: primaryWords, secondaryWords: secondaryWords)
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
        primaryWords: Bool,
        secondaryWords: Bool
    ) -> some View {
        if actions.indices.contains(index) {
            triageButton(actions[index], primaryWords: primaryWords, secondaryWords: secondaryWords)
        }
    }

    @ViewBuilder
    private func triageButton(
        _ kind: PRTriageActionKind,
        primaryWords: Bool,
        secondaryWords: Bool
    ) -> some View {
        switch kind {
        case .reviewChanges:
            Button(action: onReviewChanges) {
                Label("Review", systemImage: AppIcon.reviewChanges.symbol)
                    .lineLimit(1)
            }
            .buttonStyle(PRButtonStyle(.primary, inset: PRStyle.inset, iconOnly: !primaryWords))
            .accessibilityLabel("Review changes")
            .accessibilityIdentifier("pr-triage-review-changes")
        case .merge:
            Button {
                isConfirmingMerge = true
            } label: {
                Label("Merge", systemImage: AppIcon.merged.symbol)
                    .lineLimit(1)
            }
            .buttonStyle(PRButtonStyle(.tinted, inset: PRStyle.inset, iconOnly: !primaryWords))
            .tint(Color.toneGood)
            .accessibilityLabel(liveDetail.mergeActionTitle)
            .accessibilityIdentifier("pr-triage-merge")
        case .approve:
            let isApproved = session.yourReview == .approved
            Button(action: onApprove) {
                Label(isApproved ? "Approved" : "Approve", systemImage: AppIcon.reviewApproved.symbol)
                    .lineLimit(1)
            }
            .buttonStyle(PRButtonStyle(isApproved ? .chosen : .tinted, inset: PRStyle.inset, iconOnly: !primaryWords))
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
            .buttonStyle(PRButtonStyle(.neutral, inset: PRStyle.inset, iconOnly: !secondaryWords))
            .accessibilityLabel("Ask AI")
            .accessibilityIdentifier("pr-triage-ask")
        case .nextPR:
            Button {
                onNextPR?()
            } label: {
                Label("Next PR", systemImage: AppIcon.nextPullRequest.symbol)
                    .lineLimit(1)
            }
            .buttonStyle(PRButtonStyle(.neutral, inset: PRStyle.inset, iconOnly: !secondaryWords))
            .accessibilityLabel("Next PR")
            .accessibilityIdentifier("pr-triage-next-pr")
        }
    }
}
