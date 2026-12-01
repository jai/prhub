import DurableNetworking
import Foundation
@testable import PRKit
import PRKitTestSupport
import Synchronization
import Testing

/// A PR's Ask AI chat after its sheet closes: followed until it answers, the answer unread until the chat opens again,
/// each PR's chat on its own (Jai's feedback, fb_7cdbe8f2).
@MainActor
struct PRAskActivityTests {
    @MainActor
    final class Host: PRKitHost {
        let access = PRViewerAccess.offline
        let configuration = PRKitConfiguration.everything
        let outbox: (any PRKitOutbox)? = nil
        let apnsEnvironment = "sandbox"
        let samples: PRSampleSet?
        let launchOptions = PRKitLaunchOptions.none
        let transport: any HTTPTransport = UnexpectedTransport()
        func log(_: String) {}
        func receive(_: PRKitEvent) {}

        init(chat: PRAskChat) {
            var samples = PRSampleSet(samples: [], mergedReviewed: [], mergedMine: [], answersOnPhone: true)
            samples.askChat = chat
            self.samples = samples
        }
    }

    private let ref = PullRequestRef(repo: "acme/api", number: 7)
    private let other = PullRequestRef(repo: "acme/web", number: 412)
    private let clock = TestClock()

    private func chat(isWorking: Bool) -> PRAskChat {
        PRAskChat(
            messages: [.init(id: "m1", role: "you", text: "Is it tested?", anchor: nil)],
            isWorking: isWorking, activity: isWorking ? "Reading the repo" : nil, problem: nil, costCents: nil
        )
    }

    private func kit(_ chat: PRAskChat) -> PRKitController {
        let kit = PRKitController(host: Host(chat: chat), storage: .inMemory(), network: PRNetwork(isOnline: true))
        let clock = clock
        kit.model.sleep = { try await clock.sleep(for: $0) }
        return kit
    }

    @Test func aChatThatAnswersAfterItsSheetClosedWaitsAsUnread() async throws {
        let kit = kit(chat(isWorking: false))
        kit.model.askActivities[ref] = PRAskActivity(ref: ref, phase: .working("Thinking"))
        kit.model.followAskAway(ref)
        try await settle("the answer is unread") { kit.model.askActivities[ref]?.phase == .answered }
        #expect(kit.model.askAwayFollows[ref] == nil)
    }

    @Test func aChatStillWorkingSaysWhatTheAgentIsDoingAndIsReadAgain() async throws {
        let kit = kit(chat(isWorking: true))
        kit.model.followAskAway(ref)
        try await settle("working") { kit.model.askActivities[ref]?.phase == .working("Reading the repo") }
        #expect(kit.model.askActivities[ref]?.words == "Reading the repo…")
        try await clock.advance(by: PRSession.askPollInterval, afterSleepers: 1)
        #expect(kit.model.askAwayFollows[ref] != nil, "still read while it works")
        kit.model.askSheetOpened(ref)
    }

    @Test func aReadThatSaysTheSameLeavesTheListAsItIs() async throws {
        let kit = kit(chat(isWorking: true))
        kit.model.followAskAway(ref)
        try await settle("working") { kit.model.askActivities[ref]?.phase == .working("Reading the repo") }
        let isRedrawn = Mutex(false)
        withObservationTracking { _ = kit.model.askActivities } onChange: { isRedrawn.withLock { $0 = true } }
        try await clock.advance(by: PRSession.askPollInterval, afterSleepers: 1)
        // The second read is over once it waits for the third.
        try await clock.advance(by: PRSession.askPollInterval, afterSleepers: 1)
        #expect(!isRedrawn.withLock { $0 })
        kit.model.askSheetOpened(ref)
    }

    @Test func openingTheChatReadsTheAnswerAndStopsFollowing() async throws {
        let kit = kit(chat(isWorking: true))
        kit.model.followAskAway(ref)
        try await settle("working") { kit.model.askActivities[ref] != nil }
        kit.model.askSheetOpened(ref)
        #expect(kit.model.askAwayFollows[ref] == nil)

        kit.model.askActivities[ref] = PRAskActivity(ref: ref, phase: .answered)
        kit.model.askSheetOpened(ref)
        #expect(kit.model.askActivities[ref]?.phase == .active, "read answer stays an active chat on the PR")
        #expect(kit.model.askActivities[ref]?.showsOnListRow == false, "already-read chat clears the list row")
    }

    @Test func eachPRsChatIsItsOwn() async throws {
        let kit = kit(chat(isWorking: false))
        kit.model.askActivities[other] = PRAskActivity(ref: other, phase: .working("Thinking"))
        kit.model.followAskAway(ref)
        try await settle("this PR's answer") { kit.model.askActivities[ref]?.phase == .answered }
        #expect(kit.model.askActivities[other]?.phase == .working("Thinking"))
        kit.model.askSheetOpened(ref)
        #expect(kit.model.askActivities[ref]?.phase == .active)
        #expect(kit.model.askActivities[other]?.phase == .working("Thinking"))
        #expect(kit.model.askActivities.filter(\.value.showsOnListRow).keys.map(\.number) == [other.number])
    }

    @Test func theOpenSheetSaysWorkingThenActiveOnceItAnswersInSight() {
        let kit = kit(chat(isWorking: false))
        kit.model.askSheetRead(ref, chat: chat(isWorking: true), isOnItsWay: false)
        #expect(kit.model.askActivities[ref]?.phase == .working("Reading the repo"))
        kit.model.askSheetRead(ref, chat: chat(isWorking: false), isOnItsWay: false)
        #expect(kit.model.askActivities[ref]?.phase == .active)
        kit.model.askSheetRead(
            ref, chat: PRAskChat(messages: [], isWorking: false, activity: nil, problem: nil, costCents: nil),
            isOnItsWay: false
        )
        #expect(kit.model.askActivities[ref] == nil, "an empty chat has no activity")
        kit.model.askSheetRead(ref, chat: nil, isOnItsWay: true)
        #expect(kit.model.askActivities[ref]?.isWorking == true, "a question on its way counts as working")
    }

    @Test func hydratingAnExistingChatOnPROpenShowsActiveWithoutOpeningTheSheet() async {
        let answered = PRAskChat(
            messages: [
                .init(id: "q1", role: "you", text: "Is it tested?", anchor: nil),
                .init(id: "a1", role: "agent", text: "Yes.", anchor: nil),
            ],
            isWorking: false, activity: nil, problem: nil, costCents: 5
        )
        let kit = kit(answered)
        let session = kit.model.session(for: ref)
        #expect(kit.model.askActivities[ref] == nil)

        await session.hydrateAskIfNeeded()

        #expect(session.askChat == answered)
        #expect(kit.model.askActivities[ref]?.phase == .active)
        #expect(kit.model.askActivities[ref]?.words == "Active chat")
        #expect(kit.model.askActivities[ref]?.showsOnListRow == false)
        #expect(kit.model.askAwayFollows[ref] == nil)
    }

    @Test func hydratingAWorkingChatOnPROpenShowsWorkingAndFollowsUntilAnswered() async {
        let kit = kit(chat(isWorking: true))
        let session = kit.model.session(for: ref)

        await session.hydrateAskIfNeeded()

        #expect(kit.model.askActivities[ref]?.phase == .working("Reading the repo"))
        #expect(kit.model.askAwayFollows[ref] != nil, "a working chat hydrated on open is followed in the background")
        kit.model.askSheetOpened(ref)
    }

    @Test func hydratingPreservesAnUnreadAnswerUntilTheSheetOpens() async {
        let kit = kit(chat(isWorking: false))
        kit.model.askActivities[ref] = PRAskActivity(ref: ref, phase: .answered)
        let session = kit.model.session(for: ref)

        await session.hydrateAskIfNeeded()

        #expect(kit.model.askActivities[ref]?.phase == .answered)
    }

    @Test func hydratingAnEmptyChatLeavesNoActivity() async {
        let empty = PRAskChat(messages: [], isWorking: false, activity: nil, problem: nil, costCents: nil)
        let kit = kit(empty)
        let session = kit.model.session(for: ref)

        await session.hydrateAskIfNeeded()

        #expect(kit.model.askActivities[ref] == nil)
    }

    @Test func keptAskChatHydratesImmediatelyOfflineWhenSessionInitializes() async throws {
        let storage = PRKitStorage.inMemory()
        let payload = Data("""
        {"messages":[{"id":"q1","role":"you","text":"Is it tested?","anchor":null},
        {"id":"a1","role":"agent","text":"Yes.","anchor":null}],"isWorking":false}
        """.utf8)
        let access = PRViewerAccess(baseURL: { URL(string: "https://worker.test")! }, bearer: { "t" }, discard: {})
        let onlineClient = PRViewerClient(access: access) { request in
            (payload, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let online = PRsModel(client: onlineClient, storage: storage, network: PRNetwork(isOnline: true))
        _ = try await online.readAsk(ref)

        let offlineClient = PRViewerClient(access: access) { _ in throw URLError(.notConnectedToInternet) }
        let offline = PRsModel(client: offlineClient, storage: storage, network: PRNetwork(isOnline: false))
        let session = offline.session(for: ref)

        #expect(session.askChat?.messages.count == 2)
        #expect(offline.askActivities[ref]?.phase == .active)
        #expect(offline.askAwayFollows[ref] == nil)
    }
}
