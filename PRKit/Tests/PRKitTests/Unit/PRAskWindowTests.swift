import DurableNetworking
import Foundation
@testable import PRKit
import PRKitCore
import PRKitDesign
import PRKitTestSupport
import SwiftUI
import Testing

@MainActor
struct PRAskWindowTests {
    private func makeController() -> PRKitController {
        let model = PRsModel(
            client: PRViewerClient(access: .offline, transport: UnexpectedTransport()),
            storage: .inMemory(),
            network: PRNetwork(isOnline: false)
        )
        return PRKitController(model: model)
    }

    @Test func pullRequestRefRoundTripsThroughCodableForWindowRestoration() throws {
        let ref = PullRequestRef(repo: "acme/web", number: 412)
        let data = try JSONEncoder().encode(ref)
        let decoded = try JSONDecoder().decode(PullRequestRef.self, from: data)
        #expect(decoded == ref)
    }

    @Test func popOutSharesLiveSessionDismissesSheetAndSurvivesNavigationAwayAndBack() {
        let kit = makeController()
        let ref = PullRequestRef(repo: "acme/web", number: 412)
        let session = kit.model.session(for: ref)
        session.isShowingAsk = true
        session.askAnchor = PRAskQuestion.Anchor(path: "src/retry.ts", line: 18, side: "RIGHT", code: "retry()")
        session.askDraft = "Does retry preserve idempotency keys?"
        session.askChat = PRAskChat(
            messages: [PRAskChat.Message(id: "m1", role: "agent", text: "Yes, the key is reused.", anchor: nil)],
            isWorking: false, activity: nil, problem: nil, costCents: 4
        )

        var openedRefs: [PullRequestRef] = []
        session.popOutAsk { openedRefs.append($0) }

        #expect(openedRefs == [ref])
        #expect(!session.isShowingAsk, "popping out dismisses the modal sheet")
        #expect(session.isAskWindowOpen, "session is reserved for the standalone Ask window")
        #expect(session.isAskPresented)

        // Standalone Ask window appears and resolves the exact same live session.
        let windowToken = UUID()
        let windowSession = kit.askSession(for: ref)
        kit.model.registerAskWindow(windowSession, token: windowToken)
        #expect(windowSession === session)
        #expect(windowSession.askDraft == "Does retry preserve idempotency keys?")
        #expect(windowSession.askAnchor?.path == "src/retry.ts")
        #expect(windowSession.askChat?.messages.count == 1)

        // Navigating to another PR and back to this PR (even with different repo casing) reconnects to the live session.
        let reopened = kit.model.session(for: PullRequestRef(repo: "Acme/Web", number: 412))
        #expect(reopened === session)

        // Closing the standalone window releases it so subsequent opens make a fresh session.
        windowSession.askWindowClosed(token: windowToken)
        #expect(!session.isAskWindowOpen)
        let afterClose = kit.model.session(for: ref)
        #expect(afterClose !== session)
    }

    @Test func overlappingWindowRedrawTokensNeverDropActiveAskWindow() {
        let kit = makeController()
        let ref = PullRequestRef(repo: "acme/api", number: 77)
        let session = kit.model.session(for: ref)
        let firstToken = UUID()
        let secondToken = UUID()

        kit.model.registerAskWindow(session, token: firstToken)
        kit.model.registerAskWindow(session, token: secondToken)

        // Old view disappears after new view appeared: active registration must remain intact.
        session.askWindowClosed(token: firstToken)
        #expect(session.isAskWindowOpen)
        #expect(kit.askSession(for: ref) === session)

        // Closing the remaining window finally unregisters it.
        session.askWindowClosed(token: secondToken)
        #expect(!session.isAskWindowOpen)
    }

    @Test func openAskFocusesExistingStandaloneWindowInsteadOfDuplicatingSheet() {
        let kit = makeController()
        let ref = PullRequestRef(repo: "acme/web", number: 99)
        let session = kit.model.session(for: ref)
        let token = UUID()
        var focused: [PullRequestRef] = []
        kit.model.onOpenAskWindow = { focused.append($0) }
        kit.model.registerAskWindow(session, token: token)

        let anchor = PRAskQuestion.Anchor(path: "src/app.ts", line: 42, side: "RIGHT", code: "init()")
        session.openAsk(about: anchor)

        #expect(focused == [ref], "focuses the already popped-out Ask window")
        #expect(!session.isShowingAsk, "does not open a duplicate modal sheet")
        #expect(session.askAnchor?.line == 42)
    }

    @Test func multiplePullRequestsCanBePoppedOutIndependently() {
        let kit = makeController()
        let firstRef = PullRequestRef(repo: "acme/web", number: 1)
        let secondRef = PullRequestRef(repo: "acme/api", number: 2)
        let firstSession = kit.model.session(for: firstRef)
        let secondSession = kit.model.session(for: secondRef)
        let firstToken = UUID()
        let secondToken = UUID()

        kit.model.registerAskWindow(firstSession, token: firstToken)
        kit.model.registerAskWindow(secondSession, token: secondToken)

        #expect(kit.askSession(for: firstRef) === firstSession)
        #expect(kit.askSession(for: secondRef) === secondSession)
        #expect(firstSession !== secondSession)

        firstSession.askWindowClosed(token: firstToken)
        #expect(!firstSession.isAskWindowOpen)
        #expect(secondSession.isAskWindowOpen)
    }

    @Test func userBubbleColumnLeavesLeadingMarginAndExpandsAcrossWideWindows() {
        let narrow = PRAskUserColumnLayout.widest(in: 370)
        #expect(narrow == 370 - ChatStyle.otherSide)

        let sheet = PRAskUserColumnLayout.widest(in: 528)
        #expect(sheet > 528 * 0.75, "wider than AgentChatKit's 75% cap")
        #expect(sheet <= 528 - ChatStyle.otherSide)

        let wideWindow = PRAskUserColumnLayout.widest(in: 900)
        #expect(wideWindow == 900 * PRAskUserColumnLayout.maxShare)
    }

    @Test func chatThemePopulatesAllTypographyRolesAndTracksMacScale() {
        let theme = ChatTheme.prHub
        #expect(theme.typography.meta != nil)
        #expect(theme.typography.objectTitle != nil)
        #expect(theme.typography.body != nil)
        #expect(theme.typography.control != nil)
        #expect(theme.typography.body?.lineSpacing == PRStyle.bodyLineSpacing)

        #if os(macOS)
            #expect(Font.baseSize(.footnote) == DesignTokens.macStyles[.footnote]?.size)
            let standard = ChatTheme.prHub(macScale: 1.0)
            let standardAgain = ChatTheme.prHub(macScale: 1.0)
            let large = ChatTheme.prHub(macScale: 1.5)
            #expect(standard.typography == standardAgain.typography)
            #expect(standard.typography != large.typography)
        #else
            #expect(Font.baseSize(.footnote) == DesignTokens.styles[.footnote]?.size)
        #endif
    }
}
