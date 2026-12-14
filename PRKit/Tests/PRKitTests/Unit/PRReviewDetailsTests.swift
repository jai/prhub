import Foundation
@testable import PRKit
import PRKitTestSupport
import Synchronization
import Testing

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct PRReviewDetailsTests {
    private let ref = PullRequestRef(repo: "acme/web", number: 7)
    private let statusPath = "/prs/acme/web/7/key-lines-status"
    private let worker = PRMirrorWorker()

    private nonisolated static let legacyAnswer = #"{"items":[],"context":100,"leftOut":[]}"#
    private static let ticketlessAnswer = """
    {"items":[],"context":100,"leftOut":[],"summary":{"risk":"low","riskWhy":"Small change","points":[],"bugs":[]}}
    """

    private var access: PRViewerAccess {
        PRViewerAccess(baseURL: { URL(string: "https://worker.test")! }, bearer: { "test" }, discard: {})
    }

    private func model(isOnline: Bool = true) -> PRsModel {
        let worker = worker
        let client = PRViewerClient(access: access) { try await worker.answer($0) }
        return PRsModel(client: client, storage: .inMemory(), network: PRNetwork(isOnline: isOnline))
    }

    private func session(_ model: PRsModel, queued: Bool = true, opening: PROpening? = nil) throws -> PRSession {
        let detail = try PullRequestDetail.decode(Data(PRTestPayload.detail(head: "old").utf8))
        return PRSession(
            ref: ref, title: nil, content: PRContent(detail: detail, document: nil),
            initiallyQueuedReviewHead: queued ? detail.head : nil, tappedAt: 0, model: model, opening: opening
        )
    }

    @Test(arguments: [200, 202, 204, 404, 412])
    func theReadOnlyRouteDecodesTheWorkersStatus(_ code: Int) async throws {
        let body = Data(Self.legacyAnswer.utf8)
        let statusPath = statusPath
        let client = PRViewerClient(access: access) { request in
            let url = try #require(request.url)
            #expect(request.httpMethod == "GET")
            #expect(url.path == statusPath)
            #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems == [
                URLQueryItem(name: "head", value: "old"),
            ])
            let response = try #require(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil))
            return (body, response)
        }
        switch try (code, await client.keyLinesStatus(for: ref, head: "old")) {
        case let (200, .finished(data)):
            #expect(data == body)
        case (202, .generating), (204, .idle), (404, .idle), (412, .notConfigured):
            break
        default:
            Issue.record("Wrong review job status for HTTP \(code)")
        }
    }

    @Test(arguments: [
        #"{"error":"Sign in and set your Anthropic key to use AI."}"#,
        #"{"error":"AI is unavailable.","code":"not_configured"}"#,
    ])
    func aHistoricalConfigurationFailureClearsTheQueueHintWithoutAnAISetupPrompt(_ payload: String) async throws {
        await worker.answer(statusPath, body: payload)
        let page = try session(model())
        #expect(page.reviewCardDetails?.keyLines == .generating)

        try await page.watchReviewDetails(#require(page.reviewWatch))

        #expect(page.reviewCardDetails == nil)
    }

    @Test func aFailedGenerationSurfacesTheWorkerMessage() async throws {
        await worker.answer(statusPath, body: #"{"error":"The model could not review this PR."}"#)
        guard case let .failed(reason) = try await model().reviewJobStatus(for: ref, head: "old") else {
            Issue.record("The job's failure was not surfaced")
            return
        }
        #expect(reason == "The model could not review this PR.")
    }

    @Test func issue168IdleOwnKeyShowsGenerateWithoutStartingAndShowsTheBillingCauseAfterTap() async throws {
        let paths = Mutex<[String]>([])
        let cause = "Anthropic says your account is out of credit. Add billing at console.anthropic.com."
        let statusPath = statusPath
        let client = PRViewerClient(access: access) { request in
            let url = try #require(request.url)
            paths.withLock { $0.append(url.path) }
            let checking = url.path == statusPath
            if !checking {
                #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(
                    URLQueryItem(name: "context", value: String(PRKeyLines.defaultContext))
                ) == true)
            }
            let body = checking ? Data() : Data(#"{"error":"\#(cause)","code":"anthropic_billing"}"#.utf8)
            let response = try #require(HTTPURLResponse(
                url: url, statusCode: checking ? 204 : 200, httpVersion: nil, headerFields: nil
            ))
            return (body, response)
        }
        let model = PRsModel(client: client, storage: .inMemory())
        model.featureSource = {
            var config = PRKitConfiguration.everything
            config.keyLinesOnDemand = true
            return config
        }
        let page = try session(model, queued: false)
        try await page.watchReviewDetails(#require(page.reviewWatch))

        #expect(paths.withLock { $0 } == [statusPath])
        #expect(page.reviewCardDetails?.generationAction == .generate)
        #expect(page.reviewCardDetails?.notice?.contains("Anthropic credits") == true)
        await page.generateReviewDetails()

        #expect(paths.withLock { $0 } == [statusPath, "/prs/acme/web/7/key-lines"])
        #expect(page.reviewCardDetails?.notice == cause)
    }

    @Test func issue168GenerateQueuesOnceAndFollowsTheResult() async throws {
        let requestPath = "/prs/acme/web/7/key-lines"
        await worker.answer(requestPath, statuses: [202])
        await worker.gate(requestPath)
        let model = model()
        model.featureSource = {
            var config = PRKitConfiguration.everything
            config.keyLinesOnDemand = true
            return config
        }
        let page = try session(model, queued: false)
        let firstTap = Task { await page.generateReviewDetails() }
        try await worker.waitForRequest(requestPath)
        #expect(page.reviewCardDetails?.summary == .generating)
        await page.generateReviewDetails()
        await worker.open(requestPath)
        await firstTap.value

        let watch = try #require(page.reviewWatch)
        #expect(watch.wasQueued)
        await worker.answer(statusPath, body: Self.ticketlessAnswer)
        await page.watchReviewDetails(watch)

        #expect(page.reviewCardDetails?.summary == .ready)
        #expect(await worker.count("/key-lines") == 1)
    }

    @Test(arguments: [false, true])
    func issue168AnIdleReviewSurvivesAPollingBlip(_ usesOwnKey: Bool) async throws {
        await worker.answer(statusPath, statuses: [503])
        let model = model()
        model.featureSource = {
            var config = PRKitConfiguration.everything
            config.keyLinesOnDemand = usesOwnKey
            return config
        }
        let page = try session(model, queued: false)
        try await page.watchReviewDetails(#require(page.reviewWatch))

        if usesOwnKey {
            #expect(page.reviewCardDetails?.generationAction == .generate)
            #expect(page.reviewCardDetails?.summary == .hidden)
        } else {
            #expect(page.reviewCardDetails == nil)
        }
        #expect(await worker.count("/key-lines-status") == 1)
    }

    @Test func issue168OnlyTappingTryAgainBypassesACachedOwnKeyFailure() async throws {
        let statusPath = statusPath
        let retried = Mutex<[Bool]>([])
        let client = PRViewerClient(access: access) { request in
            let url = try #require(request.url)
            let isStatus = url.path == statusPath
            if !isStatus {
                let retry = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                    .contains(URLQueryItem(name: "retry", value: "1")) == true
                retried.withLock { $0.append(retry) }
            }
            let body = isStatus ? #"{"error":"Add Anthropic credits and try again.","code":"anthropic_billing"}"#
                : #"{"items":[],"context":100,"leftOut":[]}"#
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (Data(body.utf8), response)
        }
        let model = PRsModel(client: client, storage: .inMemory())
        model.featureSource = {
            var config = PRKitConfiguration.everything
            config.keyLinesOnDemand = true
            return config
        }
        let page = try session(model, queued: false)
        try await page.watchReviewDetails(#require(page.reviewWatch))

        #expect(page.reviewCardDetails?.notice == "Add Anthropic credits and try again.")
        #expect(page.reviewCardDetails?.generationAction == .retry)
        #expect(retried.withLock { $0 }.isEmpty)
        await page.generateReviewDetails()
        #expect(retried.withLock { $0 } == [true])
        #expect(page.reviewCardDetails?.keyLines == .ready)
    }

    @Test(arguments: [204, 412])
    func anIdleOrUnconfiguredResponseClearsTheGeneratingCardFromAStaleQueueHint(_ status: Int) async throws {
        await worker.answer(statusPath, statuses: [status])
        let page = try session(model())
        let watch = try #require(page.reviewWatch)
        #expect(watch.wasQueued)
        #expect(page.reviewCardDetails?.keyLines == .generating)

        await page.watchReviewDetails(watch)

        #expect(page.reviewCardDetails == nil)
        #expect(await worker.count("/key-lines-status") == 1)
    }

    @Test func anOfflinePageDoesNotQueryEvenWithAnEarlierWatch() async throws {
        let model = model()
        let page = try session(model)
        let watch = try #require(page.reviewWatch)
        model.network.update(false)

        #expect(page.reviewWatch == nil)
        await page.watchReviewDetails(watch)

        #expect(page.reviewCardDetails?.summary != .generating)
        #expect(await worker.count("/key-lines-status") == 0)
    }

    @Test func goingOfflineWhileGeneratingPreventsAnotherRead() async throws {
        await worker.answer(statusPath, statuses: [202, 204])
        let model = model()
        let network = model.network
        model.sleep = { _ in await network.update(false) }
        let page = try session(model)

        try await page.watchReviewDetails(#require(page.reviewWatch))

        #expect(page.reviewWatch == nil)
        #expect(page.reviewCardDetails?.summary != .generating)
        #expect(await worker.count("/key-lines-status") == 1)
    }

    @Test func anAnswerThatArrivesAfterThePRMovesCannotReplaceTheNewHeadsCard() async throws {
        await worker.answer(statusPath, body: Self.ticketlessAnswer)
        await worker.answer("/prs/acme/web/7/detail", body: PRTestPayload.detail(head: "new"))
        await worker.gate(statusPath)
        let page = try session(model())
        let watch = try #require(page.reviewWatch)
        let reading = Task { await page.watchReviewDetails(watch) }
        try await worker.waitForRequest(statusPath)

        let moved = await page.readNewestCommit()
        await worker.open(statusPath)
        await reading.value

        #expect(moved)
        #expect(page.content?.detail.head == "new")
        #expect(page.reviewCardDetails == nil)
        #expect(page.summary == nil)
    }

    @Test func aMovedJobRefreshesOnceAndFollowsTheNewHead() async throws {
        await worker.answer(statusPath, body: #"{"error":"The PR moved on.","moved":true}"#)
        await worker.answer("/prs/acme/web/7/detail", body: PRTestPayload.detail(head: "new"))
        let page = try session(model())
        try await page.watchReviewDetails(#require(page.reviewWatch))

        let next = try #require(page.reviewWatch)
        #expect(next.head == "new")
        #expect(!next.wasQueued)
        #expect(await worker.count("/detail") == 1)

        await worker.answer(statusPath, body: Self.ticketlessAnswer)
        await page.watchReviewDetails(next)

        #expect(page.reviewCardDetails?.summary == .ready)
        #expect(await worker.count("/detail") == 1)
    }

    @Test func aMovedBackgroundJobEndsLoadingOnAnAlreadyOpenDiff() async throws {
        await worker.answer("/prs/acme/web/7/key-lines", body: Self.legacyAnswer)
        await worker.answer(statusPath, body: #"{"error":"The PR moved on.","moved":true}"#)
        await worker.answer("/prs/acme/web/7/detail", body: PRTestPayload.detail(head: "new"))
        let page = try session(model())
        page.isDiffOnScreen = true
        await page.loadKeyLines()
        guard case .ready = page.keyLines else {
            Issue.record("The old head never loaded in the diff")
            return
        }

        try await page.watchReviewDetails(#require(page.reviewWatch))

        #expect(page.content?.detail.head == "new")
        guard case let .failed(reason) = page.keyLines else {
            Issue.record("The background head refresh left the Key lines panel loading")
            return
        }
        #expect(reason == "This PR has moved on to a newer commit. Open it again to see that one.")
        #expect(await worker.count("/key-lines") == 1)
    }

    @Test(arguments: [
        legacyAnswer,
        #"{"error":"The model could not review this PR."}"#,
        #"{"error":"The PR moved on.","moved":true}"#,
    ])
    func aLateKeyLinesReplyStopsTheSpinnerWhenAStalePRIsRefreshed(_ reply: String) async throws {
        let keyLinesPath = "/prs/acme/web/7/key-lines"
        await worker.answer(keyLinesPath, body: reply)
        await worker.gate(keyLinesPath)
        await worker.answer("/prs/acme/web/7/detail", body: PRTestPayload.detail(head: "new"))
        let newer = PullRequestRow(
            repo: ref.repo, number: ref.number, title: "Updated PR", head: "new", revision: "new",
            diff: .ready, detail: "new", status: nil
        )
        let page = try session(model(), queued: false, opening: PROpening(source: .list, cache: .stale, reads: newer))
        let reading = Task { await page.loadKeyLines() }
        try await worker.waitForRequest(keyLinesPath)

        await page.loadIfNeeded()
        await worker.open(keyLinesPath)
        await reading.value

        #expect(page.content?.detail.head == "new")
        guard case let .failed(reason) = page.keyLines else {
            Issue.record("The old request left the Key lines panel loading")
            return
        }
        #expect(reason == "This PR has moved on to a newer commit. Open it again to see that one.")
        #expect(await worker.count("/key-lines") == 1)
    }

    @Test(arguments: [true, false])
    func aCompletedAnswerOmitsInapplicableOrLegacySections(_ hasSummary: Bool) async throws {
        await worker.answer(statusPath, body: hasSummary ? Self.ticketlessAnswer : Self.legacyAnswer)
        let page = try session(model(), queued: false)

        try await page.watchReviewDetails(#require(page.reviewWatch))

        let details = try #require(page.reviewCardDetails)
        #expect(details.scope == .hidden)
        #expect(details.summary == (hasSummary ? .ready : .hidden))
        #expect(details.keyLines == .ready)
        #expect(details.keyLineCount == 0)
    }

    @Test func aLongRunningJobStopsTheGeneratingState() async throws {
        await worker.answer(statusPath, statuses: [202, 202])
        let model = model()
        let clock = Mutex(ContinuousClock.now)
        model.now = { clock.withLock { $0 } }
        model.sleep = { _ in clock.withLock { $0 = $0.advanced(by: .seconds(601)) } }
        let page = try session(model)

        try await page.watchReviewDetails(#require(page.reviewWatch))

        let details = try #require(page.reviewCardDetails)
        #expect(details.notice != nil)
        #expect(details.scope != .generating)
        #expect(details.summary != .generating)
        #expect(details.keyLines != .generating)
    }
}
