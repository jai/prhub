import Foundation
@testable import PRKit
import PRKitCore
import PRKitTestSupport
import SwiftUI
import Testing

/// Pure policy tests for switchable handedness, thumb-zone triage ordering, compact/vertical toolbar rail adaptation,
/// unfolded split-pane ergonomics, and queue/scroll state preservation across fold transitions.
struct HandednessPolicyTests {
    @Test func defaultHandednessIsRightAndParseHandlesVariants() {
        #expect(Handedness.defaultValue == .right)
        #expect(Handedness.parse(nil) == .right)
        #expect(Handedness.parse("") == .right)
        #expect(Handedness.parse("unknown") == .right)
        #expect(Handedness.parse("right") == .right)
        #expect(Handedness.parse("Right-handed") == .right)
        #expect(Handedness.parse("left") == .left)
        #expect(Handedness.parse("  LEFT-HANDED ") == .left)
        #expect(Handedness.right.toggled == .left)
        #expect(Handedness.left.toggled == .right)
    }

    @Test func persistenceRoundTripsThroughKeyValueStore() {
        let first = InMemoryKeyValueStore()
        let second = InMemoryKeyValueStore()

        #expect(HandednessPolicy.load(from: first) == .right)
        HandednessPolicy.save(.left, to: first)
        #expect(HandednessPolicy.load(from: first) == .left)
        #expect(HandednessPolicy.load(from: second) == .right)

        HandednessPolicy.save(.right, to: first)
        #expect(HandednessPolicy.load(from: first) == .right)
    }

    @Test func edgesSplitOrderAndDiffPanelMirrorByHandedness() {
        #expect(HandednessPolicy.thumbEdge(for: .right) == .trailing)
        #expect(HandednessPolicy.oppositeEdge(for: .right) == .leading)
        #expect(HandednessPolicy.splitPaneOrder(for: .right) == .queueLeadingDetailTrailing)
        #expect(HandednessPolicy.diffPanelEdge(for: .right) == .trailing)

        #expect(HandednessPolicy.thumbEdge(for: .left) == .leading)
        #expect(HandednessPolicy.oppositeEdge(for: .left) == .trailing)
        #expect(HandednessPolicy.splitPaneOrder(for: .left) == .detailLeadingQueueTrailing)
        #expect(HandednessPolicy.diffPanelEdge(for: .left) == .leading)
    }

    @Test func triageActionOrderPlacesPrimaryControlsClosestToChosenThumb() {
        let all: [PRTriageActionKind] = [.nextPR, .askAI, .approve, .merge, .reviewChanges]

        let rightOrder = HandednessPolicy.triageActionOrder(for: .right, available: all)
        #expect(rightOrder == [.nextPR, .askAI, .approve, .merge, .reviewChanges])
        #expect(rightOrder.last == .reviewChanges)

        let leftOrder = HandednessPolicy.triageActionOrder(for: .left, available: all)
        #expect(leftOrder == [.reviewChanges, .merge, .approve, .askAI, .nextPR])
        #expect(leftOrder.first == .reviewChanges)

        // Author's own non-mergeable PR omits Approve and Merge while preserving thumb-edge priority.
        let authorSubset: [PRTriageActionKind] = [.askAI, .reviewChanges, .nextPR]
        #expect(HandednessPolicy.triageActionOrder(for: .right, available: authorSubset) == [.nextPR, .askAI, .reviewChanges])
        #expect(HandednessPolicy.triageActionOrder(for: .left, available: authorSubset) == [.reviewChanges, .askAI, .nextPR])
    }

    @Test func composerSendPlacementAdaptsForLeftHandedWhileKeepingRightHandedApprove() {
        #expect(HandednessPolicy.sendButtonAtLeading(for: .right, isApproveAction: true))
        #expect(!HandednessPolicy.sendButtonAtLeading(for: .right, isApproveAction: false))
        #expect(HandednessPolicy.sendButtonAtLeading(for: .left, isApproveAction: true))
        #expect(HandednessPolicy.sendButtonAtLeading(for: .left, isApproveAction: false))
    }

    @Test func compactRailAndSplitSidebarWidthPoliciesHandleDuoPoses() {
        #expect(HandednessPolicy.usesCompactRailLayout(isCompactWidth: true, verticalToolbarEdge: nil))
        #expect(HandednessPolicy.usesCompactRailLayout(isCompactWidth: false, verticalToolbarEdge: .trailing))
        #expect(HandednessPolicy.usesCompactRailLayout(isCompactWidth: false, verticalToolbarEdge: .leading))
        #expect(!HandednessPolicy.usesCompactRailLayout(isCompactWidth: false, verticalToolbarEdge: nil))

        #expect(HandednessPolicy.verticalRailMatchesThumb(handedness: .right, verticalToolbarEdge: .trailing))
        #expect(!HandednessPolicy.verticalRailMatchesThumb(handedness: .right, verticalToolbarEdge: .leading))
        #expect(HandednessPolicy.verticalRailMatchesThumb(handedness: .left, verticalToolbarEdge: .leading))
        #expect(!HandednessPolicy.verticalRailMatchesThumb(handedness: .left, verticalToolbarEdge: nil))

        #expect(HandednessPolicy.splitSidebarWidth(in: 0) == 320)
        #expect(HandednessPolicy.splitSidebarWidth(in: 700) == 280)
        #expect(HandednessPolicy.splitSidebarWidth(in: 900) == 324)
        #expect(HandednessPolicy.splitSidebarWidth(in: 1200) == 360)
    }

    @Test func threeGeometryClassifierDistinguishesCompactUnfoldedPortraitAndUnfoldedLandscape() {
        // 1. Folded outer display / standard iPhone / Split View half -> compact.
        #expect(PRLayoutGeometry.classify(isRegularWidth: false, width: 402, height: 874) == .compact)
        #expect(PRLayoutGeometry.classify(isRegularWidth: false, width: 874, height: 402) == .compact)
        #expect(!PRLayoutGeometry.compact.keepsPermanentSplit)
        #expect(!PRLayoutGeometry.compact.focusesOpenPRWithOverlayQueue)

        // 2. Unfolded Portrait (medium regular width ~740–830pt, taller than wide) -> focused single pane + overlay queue.
        let duoPortrait = PRLayoutGeometry.classify(isRegularWidth: true, width: 780, height: 1020)
        #expect(duoPortrait == .unfoldedPortrait)
        #expect(duoPortrait.focusesOpenPRWithOverlayQueue)
        #expect(!duoPortrait.keepsPermanentSplit)

        let mediumPortrait = PRLayoutGeometry.classify(isRegularWidth: true, width: 820, height: 1180)
        #expect(mediumPortrait == .unfoldedPortrait)

        // 3. Unfolded Landscape (wide >= 900pt, or landscape regular >= 840pt) -> permanent side-by-side split pane.
        let duoLandscape = PRLayoutGeometry.classify(isRegularWidth: true, width: 1020, height: 780)
        #expect(duoLandscape == .unfoldedLandscape)
        #expect(duoLandscape.keepsPermanentSplit)
        #expect(!duoLandscape.focusesOpenPRWithOverlayQueue)

        let compactLandscapeRegular = PRLayoutGeometry.classify(isRegularWidth: true, width: 860, height: 740)
        #expect(compactLandscapeRegular == .unfoldedLandscape)

        // Large 13-inch iPad Portrait (1032x1376) stays wide enough for permanent side-by-side split.
        let largeTabletPortrait = PRLayoutGeometry.classify(isRegularWidth: true, width: 1032, height: 1376)
        #expect(largeTabletPortrait == .unfoldedLandscape)
    }

    @MainActor
    @Test func queueNextPRAndFoldScrollStateSurviveRouteAndSessionTransitions() {
        let host = PRKitControllerTests.Host()
        let kit = PRKitController(host: host, storage: .inMemory(), network: PRNetwork(isOnline: true))
        let first = PullRequestRef(repo: "acme/web", number: 412)
        let second = PullRequestRef(repo: "acme/web", number: 413)
        let third = PullRequestRef(repo: "acme/api", number: 99)

        kit.navigation.queueRefs = [first, second, third]
        kit.navigation.listScrollOffsetY = 240

        #expect(kit.navigation.nextPR(after: first) == second)
        #expect(kit.navigation.nextPR(after: second) == third)
        #expect(kit.navigation.nextPR(after: third) == nil)
        #expect(kit.navigation.previousPR(before: second) == first)
        #expect(kit.navigation.previousPR(before: first) == nil)

        var routes: [PRRoute] = PRRoute.opening(kit.model.session(for: first), showsDiff: false)
        let firstSession = routes[0].session
        firstSession.descriptionScrollOffsetY = 380
        firstSession.diffScrollAnchor = DiffScrollAnchor(section: 1, row: 14, offsetY: 512)

        // Preserved on the session and navigation objects across compact/regular layout swaps.
        #expect(kit.navigation.listScrollOffsetY == 240)
        #expect(firstSession.descriptionScrollOffsetY == 380)
        #expect(firstSession.diffScrollAnchor == DiffScrollAnchor(section: 1, row: 14, offsetY: 512))

        // Next PR replaces the open route cleanly rather than stacking multiple PRs on Back.
        let binding = Binding(get: { routes }, set: { routes = $0 })
        let opener = PullRequestOpener(
            model: kit.model,
            stack: .routes(binding),
            nextInQueue: { kit.navigation.nextPR(after: $0) },
            replaceWithPullRequest: { routes = $0 }
        )
        #expect(opener.openNext(after: first))
        #expect(routes.count == 1)
        #expect(routes.first?.session.ref == second)
        #expect(opener.openNext(after: second))
        #expect(routes.first?.session.ref == third)
        #expect(!opener.openNext(after: third))
    }
}
