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

        #expect(HandednessPolicy.usesExtraRailClearance(edge: .leading, verticalToolbarEdge: .leading))
        #expect(!HandednessPolicy.usesExtraRailClearance(edge: .trailing, verticalToolbarEdge: .leading))
        #expect(HandednessPolicy.usesExtraRailClearance(edge: .trailing, verticalToolbarEdge: .trailing))
        #expect(!HandednessPolicy.usesExtraRailClearance(edge: .leading, verticalToolbarEdge: nil))

        #expect(HandednessPolicy.splitSidebarWidth(in: 0) == 320)
        #expect(HandednessPolicy.splitSidebarWidth(in: 700) == 280)
        #expect(HandednessPolicy.splitSidebarWidth(in: 900) == 324)
        #expect(HandednessPolicy.splitSidebarWidth(in: 1200) == 360)
    }

    @Test func outerScreenGeometryCalibrationGuardsCompactWithoutFalseTriggeringPhonesOrIPad() {
        // Real-device iPhone Duo outer display (1078x1568 @3x = 359.3x522.7pt) and ~300pt safe canvas beside a ~60pt rail.
        #expect(PRLayoutGeometry.isCompactOuterDisplay(width: 359.3, height: 522.7))
        #expect(PRLayoutGeometry.isCompactOuterDisplay(width: 300, height: 522.7))
        #expect(PRLayoutGeometry.isCompactOuterDisplay(width: 522.7, height: 359.3))
        #expect(PRLayoutGeometry.classify(isRegularWidth: false, width: 359.3, height: 522.7) == .compact)
        #expect(PRLayoutGeometry.classify(isRegularWidth: true, width: 359.3, height: 522.7) == .compact)
        #expect(PRLayoutGeometry.classify(isRegularWidth: false, width: 300, height: 522.7) == .compact)
        #expect(PRLayoutGeometry.classify(isRegularWidth: true, width: 300, height: 522.7) == .compact)
        #expect(PRLayoutGeometry.classify(isRegularWidth: true, width: 522.7, height: 359.3) == .compact)

        // Unsettled zero/negative geometry must NEVER default to unfoldedLandscape.
        #expect(PRLayoutGeometry.classify(isRegularWidth: true, width: 0, height: 0) == .compact)
        #expect(PRLayoutGeometry.classify(isRegularWidth: true, width: -1, height: 522.7) == .compact)
        #expect(!PRLayoutGeometry.classify(isRegularWidth: true, width: 0, height: 0).keepsPermanentSplit)

        // Exact calibrated guard boundaries (<= 370x600 outer compact, <= 340 tight horizontal).
        #expect(PRLayoutGeometry.isCompactOuterDisplay(width: 370, height: 600))
        #expect(!PRLayoutGeometry.isCompactOuterDisplay(width: 371, height: 600))
        #expect(!PRLayoutGeometry.isCompactOuterDisplay(width: 370, height: 601))
        #expect(PRLayoutGeometry.isTightHorizontalWidth(300))
        #expect(PRLayoutGeometry.isTightHorizontalWidth(340))
        #expect(!PRLayoutGeometry.isTightHorizontalWidth(341))

        // Tall iPhones (375x667..440x956pt) stay standard compact phones without triggering outer-compact compression.
        for (width, height) in [(375.0, 667.0), (375.0, 812.0), (393.0, 852.0), (402.0, 874.0), (440.0, 956.0)] {
            #expect(!PRLayoutGeometry.isCompactOuterDisplay(width: width, height: height))
            #expect(!PRLayoutGeometry.isTightHorizontalWidth(width))
            #expect(PRLayoutGeometry.classify(isRegularWidth: false, width: width, height: height) == .compact)
            #expect(PRCompactViewport.measure(width: width, height: height) == .standard)
        }

        // Outer screen viewport flags: both full outer window and ~300pt safe canvas enable tight & short adaptation.
        let outerWindow = PRCompactViewport.measure(width: 359.3, height: 522.7, verticalToolbarEdge: .trailing)
        #expect(outerWindow.isOuterCompact)
        #expect(outerWindow.isTightHorizontal)
        #expect(outerWindow.isShortVertical)
        #expect(outerWindow.usesTightHorizontalChrome)

        let outerCanvas = PRCompactViewport.measure(width: 300, height: 522.7, verticalToolbarEdge: nil)
        #expect(outerCanvas.isOuterCompact)
        #expect(outerCanvas.isTightHorizontal)
        #expect(outerCanvas.isShortVertical)
        #expect(outerCanvas.usesTightHorizontalChrome)

        // iPad Split View: 320x1024 narrow column gets tight horizontal protection without false-triggering outer-compact
        // short vertical chrome; 678x1024 regular Split View half stays unfoldedPortrait with standard viewport.
        let ipadNarrowSplit = PRCompactViewport.measure(width: 320, height: 1024)
        #expect(!ipadNarrowSplit.isOuterCompact)
        #expect(!ipadNarrowSplit.isShortVertical)
        #expect(ipadNarrowSplit.isTightHorizontal)
        #expect(PRLayoutGeometry.classify(isRegularWidth: false, width: 320, height: 1024) == .compact)
        #expect(PRLayoutGeometry.classify(isRegularWidth: true, width: 678, height: 1024) == .unfoldedPortrait)
        #expect(PRCompactViewport.measure(width: 678, height: 1024) == .standard)

        // Unfolded Duo & full iPad canvases stay standard and classify into unfoldedPortrait / unfoldedLandscape.
        #expect(PRCompactViewport.measure(width: 780, height: 1020) == .standard)
        #expect(PRCompactViewport.measure(width: 1020, height: 780) == .standard)
        #expect(PRCompactViewport.measure(width: 1032, height: 1376) == .standard)
        #expect(PRLayoutGeometry.classify(isRegularWidth: true, width: 1376, height: 1032) == .unfoldedLandscape)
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

    @Test func thumbTriageBarShowsOnlyOnCompactOuterDisplayAndMovesNextPRToToolbarElsewhere() {
        // Compact foldable outer display (portrait full window, ~300pt safe canvas beside rail, inside nav/tab chrome,
        // landscape, and exact 370x600 boundary) -> bar ON, toolbar Next PR OFF.
        let outerSizes: [(Double, Double)] = [
            (359.3, 522.7), (300, 522.7), (300, 440), (359.3, 440), (522.7, 359.3), (522.7, 300), (370, 600),
        ]
        for (width, height) in outerSizes {
            #expect(HandednessPolicy.showsThumbTriageBar(isMac: false, isRegularWidth: false, width: width, height: height))
            #expect(!HandednessPolicy.showsNextPRToolbarButton(
                isMac: false, isRegularWidth: false, width: width, height: height, hasNextPR: true
            ))
            #expect(!HandednessPolicy.showsNextPRToolbarButton(
                isMac: false, isRegularWidth: false, width: width, height: height, hasNextPR: false
            ))
        }

        // Exact boundary just outside compact outer envelope + unsettled zero/negative sizes -> bar OFF.
        for (width, height) in [(371.0, 600.0), (370.0, 601.0), (0.0, 0.0), (-1.0, 522.7)] {
            #expect(!HandednessPolicy.showsThumbTriageBar(isMac: false, isRegularWidth: false, width: width, height: height))
        }

        // Standard iPhone portrait & landscape -> bar OFF, toolbar Next PR ON when another PR exists.
        let standardPhones: [(Bool, Double, Double)] = [
            (false, 375, 667), (false, 375, 554), (false, 375, 812), (false, 393, 852), (false, 402, 874),
            (false, 440, 956), (false, 667, 375), (false, 667, 305), (false, 812, 375), (false, 852, 393),
            (false, 874, 402), (true, 956, 440), (true, 520, 340),
        ]
        for (isRegular, width, height) in standardPhones {
            #expect(!HandednessPolicy.showsThumbTriageBar(
                isMac: false, isRegularWidth: isRegular, width: width, height: height
            ))
            #expect(HandednessPolicy.showsNextPRToolbarButton(
                isMac: false, isRegularWidth: isRegular, width: width, height: height, hasNextPR: true
            ))
            #expect(!HandednessPolicy.showsNextPRToolbarButton(
                isMac: false, isRegularWidth: isRegular, width: width, height: height, hasNextPR: false
            ))
        }

        // iPad full / split / Slide Over & unfolded Duo -> bar OFF, toolbar Next PR ON when another PR exists.
        let iPadAndUnfolded: [(Bool, Double, Double)] = [
            (true, 1032, 1376), (true, 1376, 1032), (true, 820, 1180), (true, 1180, 820),
            (true, 780, 1020), (true, 1020, 780), (true, 678, 1024), (true, 507, 1024),
            (false, 320, 1024), (false, 320, 744), (false, 375, 1024),
        ]
        for (isRegular, width, height) in iPadAndUnfolded {
            #expect(!HandednessPolicy.showsThumbTriageBar(
                isMac: false, isRegularWidth: isRegular, width: width, height: height
            ))
            #expect(HandednessPolicy.showsNextPRToolbarButton(
                isMac: false, isRegularWidth: isRegular, width: width, height: height, hasNextPR: true
            ))
        }

        // macOS wide, narrow, and hypothetical tiny windows -> bar ALWAYS OFF, toolbar Next PR ON when next PR exists.
        let macWindows: [(Bool, Double, Double)] = [
            (true, 1440, 900), (true, 1200, 800), (true, 720, 480), (false, 300, 523), (true, 300, 523),
        ]
        for (isRegular, width, height) in macWindows {
            #expect(!HandednessPolicy.showsThumbTriageBar(
                isMac: true, isRegularWidth: isRegular, width: width, height: height
            ))
            #expect(HandednessPolicy.showsNextPRToolbarButton(
                isMac: true, isRegularWidth: isRegular, width: width, height: height, hasNextPR: true
            ))
            #expect(!HandednessPolicy.showsNextPRToolbarButton(
                isMac: true, isRegularWidth: isRegular, width: width, height: height, hasNextPR: false
            ))
        }
    }

    @MainActor
    @Test func openNextPullRequestOnScreenAdvancesOnlyFromPRDescriptionRoute() {
        let host = PRKitControllerTests.Host()
        let kit = PRKitController(host: host, storage: .inMemory(), network: PRNetwork(isOnline: true))
        let first = PullRequestRef(repo: "acme/web", number: 412)
        let second = PullRequestRef(repo: "acme/api", number: 88)
        kit.navigation.queueRefs = [first, second]

        // At the PR list (no route open) -> no Next PR action.
        #expect(kit.nextPullRequestOnScreen == nil)
        #expect(!kit.openNextPullRequestOnScreen())

        // On a PR's diff -> Next PR stays off so it never pulls the user out of an active diff.
        kit.navigation.routes = PRRoute.opening(kit.model.session(for: first), showsDiff: true)
        #expect(kit.nextPullRequestOnScreen == nil)
        #expect(!kit.openNextPullRequestOnScreen())
        #expect(kit.navigation.routes.count == 2)

        // On the PR description page -> advances cleanly to the next PR and replaces the open route.
        kit.navigation.routes = PRRoute.opening(kit.model.session(for: first), showsDiff: false)
        #expect(kit.nextPullRequestOnScreen == second)
        #expect(kit.openNextPullRequestOnScreen())
        #expect(kit.navigation.routes.count == 1)
        #expect(kit.navigation.routes.first?.session.ref == second)

        // On the last PR in the queue -> disabled.
        #expect(kit.nextPullRequestOnScreen == nil)
        #expect(!kit.openNextPullRequestOnScreen())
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
