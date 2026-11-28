import Foundation
@testable import PRKit
import PRKitCore
import PRKitTestSupport
import Synchronization
import Testing

/// Quick Labels: rule normalization/matching, persistence in `PRKeyValueStore`, seen-label tracking, and PR session
/// filtering/toggling behavior.
@MainActor
struct PRQuickLabelsTests {
    private let ref = PullRequestRef(repo: "acme/web", number: 412)

    // MARK: - Rule normalization and matching

    @Test func exactAndPrefixRulesNormalizeAndMatchCaseInsensitively() throws {
        let exact = try #require(PRQuickLabelRule(match: .exact, pattern: "  auto-merge  "))
        #expect(exact.match == .exact && exact.pattern == "auto-merge" && exact.displayText == "auto-merge")
        #expect(exact.matches("auto-merge") && exact.matches("AUTO-MERGE"))
        #expect(!exact.matches("auto-merge-later") && !exact.matches("my-auto-merge"))

        let prefix = try #require(PRQuickLabelRule(match: .prefix, pattern: " bot: "))
        #expect(prefix.match == .prefix && prefix.pattern == "bot:" && prefix.displayText == "bot:*")
        #expect(prefix.matches("bot:review") && prefix.matches("BOT:deploy") && prefix.matches("bot:"))
        #expect(!prefix.matches("my-bot:review") && !prefix.matches("bug"))

        // Trailing `*` in exact mode promotes cleanly to a prefix rule.
        let wildcard = try #require(PRQuickLabelRule(match: .exact, pattern: "bot:**"))
        #expect(wildcard == prefix)
        #expect(PRQuickLabelRule(match: .exact, pattern: "   ") == nil)
        #expect(PRQuickLabelRule(match: .exact, pattern: "***") == nil)
        #expect(PRQuickLabelRule(match: .prefix, pattern: " * ") == nil)
    }

    @Test func quickLabelsDeduplicateToggleAndRoundTripThroughRawValueAndStore() throws {
        let autoMerge = try #require(PRQuickLabelRule(match: .exact, pattern: "auto-merge"))
        let autoMergeUpper = try #require(PRQuickLabelRule(match: .exact, pattern: "AUTO-MERGE"))
        let botPrefix = try #require(PRQuickLabelRule(match: .prefix, pattern: "bot:"))
        let colonSpaces = try #require(PRQuickLabelRule(match: .exact, pattern: "needs: qa / review"))

        let configured = PRQuickLabels(rules: [autoMerge, autoMergeUpper, botPrefix, colonSpaces])
        #expect(configured.rules == [autoMerge, botPrefix, colonSpaces])
        #expect(configured.matches("auto-merge") && configured.matches("bot:review") && !configured.matches("bug"))
        #expect(configured.exactRule(for: "AUTO-MERGE") == autoMerge)
        #expect(configured.exactRule(for: "bot:review") == nil)

        let roundTripped = try #require(PRQuickLabels(rawValue: configured.rawValue))
        #expect(roundTripped == configured)
        #expect(PRQuickLabels(rawValue: "") == .empty)
        #expect(PRQuickLabels(rawValue: "not json") == nil)

        let store = InMemoryKeyValueStore()
        #expect(PRQuickLabels.load(from: store) == .empty)
        configured.save(to: store)
        #expect(PRQuickLabels.load(from: store) == configured)

        let toggledOff = configured.togglingExact("AUTO-MERGE")
        #expect(toggledOff.rules == [botPrefix, colonSpaces])
        let toggledOn = toggledOff.togglingExact("needs-qa")
        #expect(toggledOn.matches("needs-qa"))

        let parsed = PRQuickLabels.parseList("auto-merge, bot:*, needs-qa, ")
        #expect(parsed.rules.map(\.displayText) == ["auto-merge", "bot:*", "needs-qa"])
    }

    // MARK: - Seen labels

    @Test func seenLabelsMergeSortDeduplicateAndClearOnForget() {
        let store = InMemoryKeyValueStore()
        let client = PRViewerClient(access: .offline, transport: UnexpectedTransport())
        let model = PRsModel(client: client, storage: .inMemory(settings: store), network: PRNetwork(isOnline: true))

        model.recordSeenLabels([
            PRRepoLabels.Label(name: "needs-qa", color: ""),
            PRRepoLabels.Label(name: "auto-merge", color: "0e8a16"),
        ])
        model.recordSeenLabels([
            PRRepoLabels.Label(name: "NEEDS-QA", color: "5319e7"),
            PRRepoLabels.Label(name: "bot:review", color: "1d76db"),
        ])

        let saved = PRSeenLabels.load(from: store)
        #expect(saved.labels.map(\.name) == ["auto-merge", "bot:review", "needs-qa"])
        #expect(saved.color(for: "needs-qa") == "5319e7", "a newer colour replaces a blank one")

        model.forgetEverything()
        #expect(PRSeenLabels.load(from: store).isEmpty)
    }

    // MARK: - PR session quick labels filtering and toggling

    private final class Worker: Sendable {
        enum Mode { case ready(canEdit: Bool), unavailable }

        private struct State {
            var mode = Mode.ready(canEdit: true)
            var onPR = ["sample", "auto-merge"]
            var writes: [String] = []
            var refusal: String?
        }

        private let state = Mutex(State())

        var writes: [String] {
            state.withLock { $0.writes }
        }

        func set(_ mode: Mode) {
            state.withLock { $0.mode = mode }
        }

        func refuse(_ message: String?) {
            state.withLock { $0.refusal = message }
        }

        static func detail(labels: [String]) -> String {
            let held = labels.map { #"{"name":"\#($0)","color":"0e8a16"}"# }.joined(separator: ",")
            return PRTestPayload.detail().replacing(#""labels":[]"#, with: #""labels":[\#(held)]"#)
        }

        func exchange(_ request: URLRequest) async throws -> (Data, URLResponse) {
            let url = try #require(request.url)
            let answer = { (status: Int, body: String) in
                (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
            }
            if url.path().hasSuffix("/labels") {
                switch state.withLock({ $0.mode }) {
                case .unavailable:
                    return answer(404, "not found\n")
                case let .ready(canEdit):
                    return answer(200, """
                    {"labels":[
                      {"name":"auto-merge","color":"0e8a16","description":"Merge automatically"},
                      {"name":"bot:review","color":"1d76db","description":"Bot checks"},
                      {"name":"bug","color":"d73a4a","description":"Bug"},
                      {"name":"sample","color":"8250DF","description":"Sample"}
                    ],"canEdit":\(canEdit)}
                    """)
                }
            }
            let body = try JSONDecoder().decode([String: String].self, from: request.httpBody ?? Data())
            let (kind, name) = (body["kind"] ?? "", body["name"] ?? "")
            return state.withLock { state in
                state.writes.append("\(kind) \(name)")
                if let refusal = state.refusal {
                    return answer(422, #"{"error":"\#(refusal)"}"#)
                }
                state.onPR = kind == "label_add"
                    ? state.onPR.filter { $0 != name } + [name]
                    : state.onPR.filter { $0 != name }
                return answer(200, Self.detail(labels: state.onPR))
            }
        }
    }

    private func makeSession(worker: Worker, store: InMemoryKeyValueStore = InMemoryKeyValueStore()) throws -> PRSession {
        let access = PRViewerAccess(baseURL: { URL(string: "https://worker.test")! }, bearer: { "t" }, discard: {})
        let client = PRViewerClient(access: access) { try await worker.exchange($0) }
        let model = PRsModel(client: client, storage: .inMemory(settings: store), network: PRNetwork(isOnline: true))
        let detail = try PullRequestDetail.decode(Data(Worker.detail(labels: ["sample", "auto-merge"]).utf8))
        return PRSession(
            ref: ref, title: nil, content: PRContent(detail: detail, document: nil), tappedAt: 0, model: model
        )
    }

    @Test func matchingRepoLabelsBecomeQuickOptionsAndLeaveRegularChipsWithoutDuplication() async throws {
        let worker = Worker()
        let store = InMemoryKeyValueStore()
        let session = try makeSession(worker: worker, store: store)
        let detail = try #require(session.content?.detail)
        let rules = PRQuickLabels.parseList("auto-merge, bot:*")

        // Before repo labels load, matching applied labels show as quick options and non-matching stay chips.
        #expect(session.quickLabelOptions(in: detail, rules: rules).map(\.name) == ["auto-merge"])
        #expect(session.regularLabels(in: detail, rules: rules).map(\.name) == ["sample"])

        // Once repo labels load, unchecked matching repo labels appear too, and seen labels are recorded.
        await session.loadLabels()
        #expect(session.quickLabelOptions(in: detail, rules: rules).map(\.name) == ["auto-merge", "bot:review"])
        #expect(session.regularLabels(in: detail, rules: rules).map(\.name) == ["sample"])
        #expect(PRSeenLabels.load(from: store).labels.map(\.name) == ["auto-merge", "bot:review", "bug", "sample"])

        // Toggling an unchecked quick label puts it on immediately and sends label_add.
        let botReview = try #require(session.quickLabelOptions(in: detail, rules: rules).last)
        let addTask = try #require(session.toggleLabel(botReview))
        #expect(session.hasLabel("bot:review"))
        await addTask.value
        #expect(worker.writes == ["label_add bot:review"])
        #expect(session.hasLabel("bot:review"))

        // Refusal on a quick label toggle reverts state and surfaces the error message.
        worker.refuse("Protected label.")
        let removeTask = try #require(session.toggleLabel(botReview))
        await removeTask.value
        #expect(session.hasLabel("bot:review"), "reverted after refusal")
        #expect(session.labelEditing.problem == "Protected label.")
    }

    @Test func unavailableWorkerKeepsAllLabelsAsRegularChipsWithNoQuickOptions() async throws {
        let worker = Worker()
        worker.set(.unavailable)
        let session = try makeSession(worker: worker)
        let detail = try #require(session.content?.detail)
        let rules = PRQuickLabels.parseList("auto-merge, bot:*")

        await session.loadLabels()
        #expect(session.quickLabelOptions(in: detail, rules: rules).isEmpty)
        #expect(session.regularLabels(in: detail, rules: rules).map(\.name) == ["sample", "auto-merge"])
    }
}
