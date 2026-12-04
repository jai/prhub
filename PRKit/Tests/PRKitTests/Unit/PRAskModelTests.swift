import AgentChatKit
import DurableNetworking
import Foundation
@testable import PRKit
import PRKitTestSupport
import Testing

/// Harness-strict model & reasoning selection for PR Ask AI: clamping, persistence, wire encoding/decoding, and session flow.
@MainActor
struct PRAskModelTests {
    @MainActor
    private final class CaptureOutbox: PRKitOutbox {
        private(set) var questions: [PRAskQuestion] = []
        private(set) var ids: [String] = []

        func enqueue(_ job: PROutboxJob) async throws -> String {
            if case let .question(question, _) = job {
                questions.append(question)
            }
            let id = "ask-\(ids.count + 1)"
            ids.append(id)
            return id
        }

        func isQueued(_: PROutboxJob.Kind, about _: PullRequestRef) -> Bool {
            false
        }
    }

    @MainActor
    private final class Host: PRKitHost {
        let access = PRViewerAccess.offline
        var configuration: PRKitConfiguration
        let captured = CaptureOutbox()
        var outbox: (any PRKitOutbox)? {
            captured
        }

        let apnsEnvironment = "sandbox"
        let samples: PRSampleSet? = PRSampleSet(samples: [], mergedReviewed: [], mergedMine: [], answersOnPhone: true)
        let launchOptions = PRKitLaunchOptions.none
        let transport: any HTTPTransport = UnexpectedTransport()

        init(askModels: PRAIFeatureModels?) {
            configuration = PRKitConfiguration(
                features: [.askAI, .keyLines, .rewrite], orgDefault: .everyOwner, askModels: askModels
            )
        }

        func log(_: String) {}
        func receive(_: PRKitEvent) {}
    }

    private let ref = PullRequestRef(repo: "acme/api", number: 7)
    private let head = String(repeating: "a", count: 40)

    private func makeSession(_ kit: PRKitController, ref: PullRequestRef? = nil) throws -> PRSession {
        let detail = try PullRequestDetail.decode(Data("""
        {"url":"u","head":"\(head)","base":"main","headBranch":"b","author":null,"isAuthor":false,"body":"","additions":0,
        "deletions":0,"changedFiles":0,"reviewDecision":null,"mergeState":"CLEAN","labels":[],"checks":[],
        "comments":{"nodes":[]},"reviews":{"nodes":[]},"reviewThreads":{"nodes":[]},"title":null}
        """.utf8))
        return PRSession(
            ref: ref ?? self.ref, title: nil, content: PRContent(detail: detail, document: nil),
            tappedAt: 0, model: kit.model
        )
    }

    private func makeKit(askModels: PRAIFeatureModels?, storage: PRKitStorage = .inMemory()) -> (PRKitController, Host) {
        let host = Host(askModels: askModels)
        let kit = PRKitController(host: host, storage: storage, network: PRNetwork(isOnline: true))
        kit.model.answerWait = .zero
        return (kit, host)
    }

    @Test func clampingRestrictsStrictlyToAllowedModelsAndEfforts() {
        let capped = PRAIFeatureModels(
            default: PRAIModelChoice(model: "claude-sonnet-5-5", effort: "medium"),
            allowed: [
                .init(model: "claude-haiku-5-5", label: "Haiku 5.5", efforts: []),
                .init(model: "claude-sonnet-5-5", label: "Sonnet 5.5", efforts: ["low", "medium"]),
            ]
        )
        #expect(capped.clamped(nil) == PRAIModelChoice(model: "claude-sonnet-5-5", effort: "medium"))
        #expect(
            capped.clamped(PRAIModelChoice(model: "claude-opus-5-5", effort: "high"))
                == PRAIModelChoice(model: "claude-sonnet-5-5", effort: "medium"),
            "disallowed model falls back to default"
        )
        #expect(
            capped.clamped(PRAIModelChoice(model: "claude-sonnet-5-5", effort: "high"))
                == PRAIModelChoice(model: "claude-sonnet-5-5", effort: "medium"),
            "disallowed effort clamps to allowed default"
        )
        #expect(
            capped.clamped(PRAIModelChoice(model: "claude-haiku-5-5", effort: "medium"))
                == PRAIModelChoice(model: "claude-haiku-5-5", effort: nil),
            "model with no reasoning levels clears effort"
        )
        let empty = PRAIFeatureModels(default: PRAIModelChoice(model: "claude-opus-5-5", effort: "medium"), allowed: [])
        #expect(empty.clamped(nil) == nil)
    }

    @Test func selectingModelAndEffortClampsAcrossHeterogeneousEffortScales() {
        let models = PRAIFeatureModels(
            default: PRAIModelChoice(model: "claude-opus-5-5", effort: "medium"),
            allowed: [
                .init(model: "claude-haiku-5-5", label: "Haiku 5.5", efforts: []),
                .init(model: "claude-sonnet-5-5", label: "Sonnet 5.5", efforts: ["low", "medium"]),
                .init(model: "claude-opus-5-5", label: "Opus 5.5", efforts: ["low", "medium", "high"]),
            ]
        )
        let opusHigh = PRAIModelChoice(model: "claude-opus-5-5", effort: "high")
        #expect(
            models.selecting(model: "claude-sonnet-5-5", from: opusHigh)
                == PRAIModelChoice(model: "claude-sonnet-5-5", effort: "medium"),
            "switching from high to a medium-capped model clamps down"
        )
        #expect(
            models.selecting(model: "claude-haiku-5-5", from: opusHigh)
                == PRAIModelChoice(model: "claude-haiku-5-5", effort: nil),
            "switching to a model with no efforts clears effort"
        )
        #expect(
            models.selecting(model: "claude-opus-5-5", from: PRAIModelChoice(model: "claude-haiku-5-5", effort: nil))
                == PRAIModelChoice(model: "claude-opus-5-5", effort: "medium"),
            "switching back from an effort-free model uses default effort"
        )
        #expect(
            models.selecting(model: "claude-fable-5-1", from: opusHigh) == opusHigh,
            "unknown model is strictly ignored"
        )
        #expect(
            models.selecting(effort: "xhigh", from: opusHigh) == opusHigh,
            "unsupported effort is strictly ignored"
        )
        #expect(
            models.selecting(effort: "low", from: opusHigh) == PRAIModelChoice(model: "claude-opus-5-5", effort: "low")
        )
    }

    @Test func askQuestionEncodesModelAndEffortOnlyWhenSetAndChatDecodesThem() throws {
        let plain = PRAskQuestion(question: "Why?", head: head, anchor: nil)
        let plainObject = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(plain)) as? [String: Any]
        )
        #expect(plainObject["model"] == nil && plainObject["effort"] == nil)

        let chosen = PRAskQuestion(
            question: "Why?", head: head, anchor: nil, model: "claude-sonnet-5-5", effort: "high"
        )
        let chosenObject = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(chosen)) as? [String: Any]
        )
        #expect(chosenObject["model"] as? String == "claude-sonnet-5-5")
        #expect(chosenObject["effort"] as? String == "high")

        let chat = try JSONDecoder().decode(PRAskChat.self, from: Data("""
        {"messages":[],"isWorking":false,"activity":null,"problem":null,"costCents":null,
        "model":"claude-opus-5-5","effort":"medium"}
        """.utf8))
        #expect(chat.model == "claude-opus-5-5" && chat.effort == "medium")

        let legacy = try JSONDecoder().decode(PRAskChat.self, from: Data("""
        {"messages":[],"isWorking":false,"activity":null,"problem":null,"costCents":null}
        """.utf8))
        #expect(legacy.model == nil && legacy.effort == nil)
    }

    @Test func invalidModelChoiceRefusalSurfacesTheWorkersMessage() {
        let body = Data(
            #"{"error":{"code":"invalid_model_choice","message":"effort must be one of low, medium for claude-sonnet-5-5"}}"#
                .utf8
        )
        #expect(
            PRWorkerError(status: 400, body: body)
                == .refused("effort must be one of low, medium for claude-sonnet-5-5", isPermanent: true)
        )
    }

    @Test func sessionPickerSendsSelectedModelAndPersistsWithHarnessClamping() async throws {
        let storage = PRKitStorage.inMemory()
        let (kit, host) = makeKit(askModels: .sampleAsk, storage: storage)
        let session = try makeSession(kit)

        #expect(session.askModelReasoning?.chip == "Opus 5.5 · medium")
        session.applyAskModelPick(.model("claude-sonnet-5-5"))
        session.applyAskModelPick(.effort("high"))
        #expect(session.askModelReasoning?.chip == "Sonnet 5.5 · high")

        session.askDraft = "Is this thread-safe?"
        await session.sendAsk()
        #expect(host.captured.questions.count == 1)
        #expect(host.captured.questions[0].model == "claude-sonnet-5-5")
        #expect(host.captured.questions[0].effort == "high")

        // A new session on another PR inherits the saved preference, clamped when the harness narrows.
        host.configuration.askModels = PRAIFeatureModels(
            default: PRAIModelChoice(model: "claude-haiku-5-5", effort: "low"),
            allowed: [
                .init(model: "claude-haiku-5-5", label: "Haiku 5.5", efforts: ["low", "medium"]),
                .init(model: "claude-sonnet-5-5", label: "Sonnet 5.5", efforts: ["low", "medium"]),
            ]
        )
        let nextPR = try makeSession(kit, ref: PullRequestRef(repo: "acme/api", number: 8))
        #expect(nextPR.askModelChoice == PRAIModelChoice(model: "claude-sonnet-5-5", effort: "medium"))
        #expect(nextPR.askModelReasoning?.chip == "Sonnet 5.5 · medium")
    }

    @Test func sessionWithoutAskModelsHidesPickerAndOmitsModelOnSend() async throws {
        let (kit, host) = makeKit(askModels: nil)
        let session = try makeSession(kit)
        #expect(session.askModelPicker == nil)
        session.askDraft = "Explain this"
        await session.sendAsk()
        #expect(host.captured.questions.count == 1)
        #expect(host.captured.questions[0].model == nil && host.captured.questions[0].effort == nil)
    }

    @Test func activeChatDrivesDefaultChoiceAndSwitchingFlagsNewChatAndRetryUsesNewChoice() async throws {
        let (kit, host) = makeKit(askModels: .sampleAsk)
        let session = try makeSession(kit)
        session.askChat = PRAskChat(
            messages: [.init(id: "m1", role: "you", text: "Hi", anchor: nil)],
            isWorking: false, activity: nil, problem: nil, costCents: nil,
            model: "claude-haiku-5-5", effort: "low"
        )
        #expect(session.askModelChoice == PRAIModelChoice(model: "claude-haiku-5-5", effort: "low"))
        #expect(!session.askModelStartsNewChat)

        session.applyAskModelPick(.model("claude-opus-5-5"))
        session.applyAskModelPick(.effort("high"))
        #expect(session.askModelStartsNewChat)
        #expect(session.askModelChoice == PRAIModelChoice(model: "claude-opus-5-5", effort: "high"))

        // Retry after a failure sends the currently chosen model and effort rather than the failed ones.
        session.askSend = .failed(
            PRAskQuestion(question: "Try again?", head: head, anchor: nil, model: "claude-haiku-5-5", effort: "low"),
            reason: "invalid choice"
        )
        await session.retryAsk()
        #expect(host.captured.questions.last?.model == "claude-opus-5-5")
        #expect(host.captured.questions.last?.effort == "high")
    }

    @Test func askQuestionEncodesAutoApproveWhenSetAndOmitsWhenNil() throws {
        let plain = PRAskQuestion(question: "Why?", head: head, anchor: nil)
        let plainObject = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(plain)) as? [String: Any]
        )
        #expect(plainObject["autoApprove"] == nil)

        let enabled = PRAskQuestion(question: "Approve it", head: head, anchor: nil, autoApprove: true)
        let enabledObject = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(enabled)) as? [String: Any]
        )
        #expect(enabledObject["autoApprove"] as? Bool == true)

        let disabled = PRAskQuestion(question: "Review it", head: head, anchor: nil, autoApprove: false)
        let disabledObject = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(disabled)) as? [String: Any]
        )
        #expect(disabledObject["autoApprove"] as? Bool == false)
    }

    @Test func autoApproveDefaultsFalsePersistsAcrossSessionsAndControllersAndRidesOnSendAndRetry() async throws {
        let storage = PRKitStorage.inMemory()
        let (kit, host) = makeKit(askModels: .sampleAsk, storage: storage)
        let first = try makeSession(kit)
        let second = try makeSession(kit, ref: PullRequestRef(repo: "acme/api", number: 8))

        #expect(!first.askAutoApprove)
        #expect(!second.askAutoApprove)

        first.askDraft = "Review the retry loop"
        await first.sendAsk()
        #expect(host.captured.questions.last?.autoApprove == false)

        first.askAutoApprove = true
        #expect(second.askAutoApprove, "shared model updates all open Ask sessions live")
        #expect(storage.settings.bool(forKey: PRSession.askAutoApproveKey))

        first.askDraft = "Post two line comments"
        await first.sendAsk()
        #expect(host.captured.questions.last?.autoApprove == true)

        // Retry picks up the live Auto-approve state even if the failed question was originally sent with it off.
        first.askSend = .failed(
            PRAskQuestion(question: "Retry me", head: head, anchor: nil, autoApprove: false),
            reason: "offline"
        )
        await first.retryAsk()
        #expect(host.captured.questions.last?.autoApprove == true)

        // A freshly created controller using the same persisted settings restores Auto-approve as ON.
        let (restarted, restartedHost) = makeKit(askModels: .sampleAsk, storage: storage)
        let restored = try makeSession(restarted, ref: PullRequestRef(repo: "acme/api", number: 9))
        #expect(restored.askAutoApprove)
        restored.askDraft = "Approve this PR"
        await restored.sendAsk()
        #expect(restartedHost.captured.questions.last?.autoApprove == true)

        restored.askAutoApprove = false
        #expect(!storage.settings.bool(forKey: PRSession.askAutoApproveKey))
    }
}
