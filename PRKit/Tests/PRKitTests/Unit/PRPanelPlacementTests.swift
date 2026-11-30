import CoreGraphics
@testable import PRKit
import PRKitDesign
import PRKitTestSupport
import Testing

struct PRPanelPlacementTests {
    @Test func thePanelIsAColumnOnlyWhereARegularWidthHasRoomForTheDiffBesideIt() {
        let room = PanelStyle.columnWidth + PanelStyle.diffWidth
        #expect(PRPanelPlacement.fitting(width: room, isRegularWidth: true) == .column)
        #expect(PRPanelPlacement.fitting(width: room - 1, isRegularWidth: true) == .overlay)
        #expect(PRPanelPlacement.fitting(width: room * 2, isRegularWidth: false) == .overlay)
    }

    @Test func macOSAlwaysPlacesThePanelAsAColumnEvenInNarrowWindows() {
        #expect(PRPanelPlacement.fitting(width: 720, isRegularWidth: true, prefersColumn: true) == .column)
        #expect(PRPanelPlacement.fitting(width: 784, isRegularWidth: false, prefersColumn: true) == .column)
        #expect(PRPanelPlacement.fitting(width: 1200, isRegularWidth: true, prefersColumn: true) == .column)
    }

    @Test func columnWidthScalesCleanlyInNarrowMacWindowsAndCapsAtStandardColumnWidth() {
        #expect(PRPanelPlacement.columnWidth(in: 0) == PanelStyle.columnWidth)
        #expect(PRPanelPlacement.columnWidth(in: 720) == 288)
        #expect(PRPanelPlacement.columnWidth(in: 784) == 313)
        #expect(PRPanelPlacement.columnWidth(in: 980) == PanelStyle.columnWidth)
        #expect(PRPanelPlacement.columnWidth(in: 1200) == PanelStyle.columnWidth)
        #expect(PRPanelPlacement.columnWidth(in: 600) == PanelStyle.macMinColumnWidth)
    }

    @MainActor
    @Test func closePanelAndTogglePanelWorkInBothPlacements() {
        let host = PRKitControllerTests.Host()
        let kit = PRKitController(host: host, storage: .inMemory(), network: PRNetwork(isOnline: true))
        let session = kit.model.session(for: PullRequestRef(repo: "acme/api", number: 1), source: .link)

        session.placePanel(.column)
        #expect(session.isPanelOpen)
        session.closePanel()
        #expect(!session.isPanelOpen)
        session.closePanel()
        #expect(!session.isPanelOpen)
        session.togglePanel()
        #expect(session.isPanelOpen)

        session.placePanel(.overlay)
        #expect(!session.isPanelOpen)
        session.openPanel()
        #expect(session.isPanelOpen)
        session.closePanel()
        #expect(!session.isPanelOpen)
    }

    @MainActor
    @Test func pickingAKeyLineOrFileKeepsColumnOpenAndClosesOverlay() {
        let host = PRKitControllerTests.Host()
        let kit = PRKitController(host: host, storage: .inMemory(), network: PRNetwork(isOnline: true))
        let session = kit.model.session(for: PullRequestRef(repo: "acme/api", number: 1), source: .link)
        let keyLine = PRKeyLines.Item(
            path: "src/app.swift", line: 12, side: "RIGHT", kind: "risk", why: "Check error handling."
        )

        // Column mode (macOS & regular-width iPad): jumping to a key line or file keeps the sidebar open.
        session.placePanel(.column)
        #expect(session.isPanelOpen)
        session.show(keyLine)
        #expect(session.isPanelOpen, "clicking a key line in column mode keeps the sidebar open")
        #expect(session.selectedKeyLine?.id == keyLine.id)
        #expect(session.jump?.path == "src/app.swift" && session.jump?.line == 12)

        session.show(file: "src/app.swift")
        #expect(session.isPanelOpen, "clicking a file in column mode keeps the sidebar open")
        #expect(session.jump?.path == "src/app.swift" && session.jump?.line == nil)

        // Overlay mode (iPhone & compact-width iPad): jumping auto-closes the blocking overlay.
        session.placePanel(.overlay)
        session.openPanel(on: .keyLines)
        #expect(session.isPanelOpen)
        session.show(keyLine)
        #expect(!session.isPanelOpen, "tapping a key line in overlay mode closes the overlay")
        #expect(!session.isShowingNavigator)
        #expect(session.selectedKeyLine?.id == keyLine.id)

        session.openPanel(on: .files)
        #expect(session.isPanelOpen)
        session.show(file: "src/app.swift")
        #expect(!session.isPanelOpen, "tapping a file in overlay mode closes the overlay")
    }
}
