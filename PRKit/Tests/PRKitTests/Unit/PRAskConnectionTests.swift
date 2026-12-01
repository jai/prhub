import Foundation
@testable import PRKit
@testable import PRKitCore
import PRKitTestSupport
import SwiftUI
import Synchronization
import Testing

/// Ask chat connection handling across app background/resume, transient socket drops, and sustained foreground outages.
@MainActor
struct PRAskConnectionTests {
    /// Scripted Ask transport that can answer immediately, throw errors, or hold a request open until released.
    private final class ScriptedWorker: Sendable {
        enum Response: Sendable {
            case chat(isWorking: Bool, activity: String?, version: String? = nil)
            case unchanged
            case fail(any Error)
            case hold
        }

        private struct State {
            var script: [Response]
            var queries: [[String: String]] = []
            var held: CheckedContinuation<Response, Never>?
        }

        private let state: Mutex<State>

        init(_ script: [Response]) {
            state = Mutex(State(script: script))
        }

        var callCount: Int {
            state.withLock { $0.queries.count }
        }

        var queries: [[String: String]] {
            state.withLock { $0.queries }
        }

        var hasHeldRequest: Bool {
            state.withLock { $0.held != nil }
        }

        func replaceScript(_ script: [Response]) {
            state.withLock { $0.script = script }
        }

        func releaseHeld(with response: Response) {
            let continuation = state.withLock { state -> CheckedContinuation<Response, Never>? in
                let held = state.held
                state.held = nil
                return held
            }
            continuation?.resume(returning: response)
        }

        func handle(_ request: URLRequest) async throws -> (Data, URLResponse) {
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
            let next = state.withLock { state -> Response in
                state.queries.append(query)
                return state.script.count > 1 ? state.script.removeFirst() : state.script[0]
            }
            let resolved: Response = if case .hold = next {
                await withCheckedContinuation { continuation in
                    state.withLock { $0.held = continuation }
                }
            } else {
                next
            }
            return try Self.encode(resolved, for: request.url!)
        }

        private static func encode(_ response: Response, for url: URL) throws -> (Data, URLResponse) {
            switch response {
            case let .chat(isWorking, activity, version):
                let activityJSON = activity.map { "\"\($0)\"" } ?? "null"
                let body = """
                {"messages":[{"id":"q1","role":"you","text":"Is it tested?","anchor":null}],
                "isWorking":\(isWorking),"activity":\(activityJSON)}
                """
                let headers = version.map { ["Ask-Version": $0] }
                let http = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!
                return (Data(body.utf8), http)
            case .unchanged:
                let http = HTTPURLResponse(url: url, statusCode: 204, httpVersion: nil, headerFields: nil)!
                return (Data(), http)
            case let .fail(error):
                throw error
            case .hold:
                throw URLError(.unknown)
            }
        }
    }

    private let ref = PullRequestRef(repo: "acme/api", number: 7)
    private let clock = TestClock()

    private func makeModel(_ worker: ScriptedWorker, isOnline: Bool = true) -> PRsModel {
        let access = PRViewerAccess(baseURL: { URL(string: "https://worker.test")! }, bearer: { "t" }, discard: {})
        let client = PRViewerClient(access: access) { try await worker.handle($0) }
        let model = PRsModel(client: client, storage: .inMemory(), network: PRNetwork(isOnline: isOnline))
        let clock = clock
        model.sleep = { try await clock.sleep(for: $0) }
        model.now = { clock.now }
        return model
    }

    @Test func backgroundAndResumeSocketDropNeverSurfacesErrorAndReconnectsImmediately() async throws {
        let worker = ScriptedWorker([
            .chat(isWorking: true, activity: "Reading the repo", version: "v1"),
            .hold,
            .chat(isWorking: false, activity: nil, version: "v2"),
        ])
        let model = makeModel(worker)
        let session = model.session(for: ref)
        let following = Task { await session.followAsk() }
        defer { following.cancel() }

        try await settle("first read lands") { session.askChat?.activity == "Reading the repo" }
        try await clock.advance(by: PRSession.askHeldPause, afterSleepers: 1)
        try await settle("held long-poll is open") { worker.hasHeldRequest }

        // App backgrounds and iOS tears down the held socket.
        session.askScenePhaseChanged(.background)
        worker.releaseHeld(with: .fail(URLError(.networkConnectionLost)))
        try await settle("paused without scheduling a retry sleep") {
            worker.callCount == 2 && session.askFollow.resumeWait != nil
        }
        #expect(session.askError == nil)
        #expect(session.showsAskWorkingIndicator)
        #expect(clock.sleepers == 0)

        // App resumes: reconnects immediately with zero backoff delay (clock is never advanced).
        session.askScenePhaseChanged(.active)
        await following.value
        #expect(session.askError == nil)
        #expect(session.askChat?.isWorking == false)
        #expect(worker.queries == [[:], ["version": "v1", "wait": "10"], [:]])
    }

    @Test func transientSocketDropRightOnResumeStaysQuietAndRecovers() async throws {
        let worker = ScriptedWorker([
            .chat(isWorking: true, activity: "Reading the repo", version: "v1"),
            .hold,
            .fail(URLError(.networkConnectionLost)),
            .chat(isWorking: false, activity: nil, version: "v2"),
        ])
        let model = makeModel(worker)
        let session = model.session(for: ref)
        let following = Task { await session.followAsk() }
        defer { following.cancel() }

        try await settle("first read lands") { session.askChat?.activity == "Reading the repo" }
        try await clock.advance(by: PRSession.askHeldPause, afterSleepers: 1)
        try await settle("held long-poll is open") { worker.hasHeldRequest }

        session.askScenePhaseChanged(.background)
        worker.releaseHeld(with: .fail(URLError(.networkConnectionLost)))
        try await settle("paused in background") { session.askFollow.resumeWait != nil }

        // First fresh read on resume still hits a transient socket drop, then retry succeeds.
        session.askScenePhaseChanged(.active)
        try await settle("first resume attempt failed quietly") { worker.callCount == 3 && clock.sleepers == 1 }
        #expect(session.askError == nil, "single transient socket drop on resume must not flash unreachable")
        #expect(session.showsAskWorkingIndicator)

        try await clock.advance(by: PRSession.askReconnectPause, afterSleepers: 1)
        await following.value
        #expect(session.askError == nil)
        #expect(session.askChat?.isWorking == false)
    }

    @Test func sustainedForegroundOutageSurfacesUnreachableAndClearsImmediatelyOnRecovery() async throws {
        let worker = ScriptedWorker([
            .chat(isWorking: true, activity: "Reading the repo"),
            .fail(URLError(.cannotConnectToHost)),
            .fail(URLError(.cannotConnectToHost)),
            .fail(URLError(.cannotConnectToHost)),
            .chat(isWorking: true, activity: "Still reading"),
            .chat(isWorking: false, activity: nil),
        ])
        let model = makeModel(worker)
        let session = model.session(for: ref)
        let following = Task { await session.followAsk() }
        defer { following.cancel() }

        try await settle("initial read sets working state") { session.showsAskWorkingIndicator }

        // Failure 1 (t=0s): inside grace window, no unreachable banner yet.
        try await clock.advance(by: PRSession.askPollInterval, afterSleepers: 1)
        try await settle("failure 1 sleeping") { worker.callCount == 2 && clock.sleepers == 1 }
        #expect(session.askError == nil)
        #expect(session.showsAskWorkingIndicator)

        // Failure 2 (t=1s): still inside 3s grace window.
        try await clock.advance(by: PRSession.askReconnectPause, afterSleepers: 1)
        try await settle("failure 2 sleeping") { worker.callCount == 3 && clock.sleepers == 1 }
        #expect(session.askError == nil)
        #expect(session.showsAskWorkingIndicator)

        // Failure 3 (t=3s): sustained foreground outage surfaces cleanly and hides conflicting working spinner.
        try await clock.advance(by: PRSession.askPollInterval, afterSleepers: 1)
        try await settle("sustained outage surfaces") { session.askError == .unreachable }
        #expect(session.askError?.words == "Can't reach the Worker. The chat shows again when it's back.")
        #expect(!session.showsAskWorkingIndicator, "working indicator hides while unreachable banner is shown")

        // Recovery clears the error immediately and restores live activity.
        try await clock.advance(by: PRSession.askPollWait(afterFailures: 1), afterSleepers: 1)
        try await settle("error clears on recovery") {
            session.askError == nil && session.askChat?.activity == "Still reading"
        }
        #expect(session.showsAskWorkingIndicator)

        try await clock.advance(by: PRSession.askPollInterval, afterSleepers: 1)
        await following.value
        #expect(session.askError == nil)
    }

    @Test func resumeDuringBackoffInterruptsSleepImmediatelyAndClearsError() async throws {
        let worker = ScriptedWorker([
            .fail(URLError(.cannotConnectToHost)),
            .fail(URLError(.cannotConnectToHost)),
            .fail(URLError(.cannotConnectToHost)),
        ])
        let model = makeModel(worker)
        let session = model.session(for: ref)
        let following = Task { await session.followAsk() }
        defer { following.cancel() }

        try await settle("failure 1") { worker.callCount == 1 && clock.sleepers == 1 }
        try await clock.advance(by: PRSession.askReconnectPause, afterSleepers: 1)
        try await settle("failure 2") { worker.callCount == 2 && clock.sleepers == 1 }
        try await clock.advance(by: PRSession.askPollInterval, afterSleepers: 1)
        try await settle("sustained outage in backoff sleep") {
            session.askError == .unreachable && clock.sleepers == 1
        }

        // Worker is back; user backgrounds and resumes without waiting out the 4s+ backoff timer.
        worker.replaceScript([.chat(isWorking: false, activity: nil)])
        session.askScenePhaseChanged(.background)
        try await settle("backoff sleep cancelled on background") { session.askFollow.resumeWait != nil }
        #expect(clock.sleepers == 0)

        session.askScenePhaseChanged(.active)
        await following.value
        #expect(session.askError == nil)
        #expect(session.askChat?.messages.count == 1)
    }

    @Test func networkReturnDuringBackoffReconnectsImmediately() async throws {
        let worker = ScriptedWorker([
            .fail(URLError(.notConnectedToInternet)),
            .fail(URLError(.notConnectedToInternet)),
            .fail(URLError(.notConnectedToInternet)),
        ])
        let model = makeModel(worker, isOnline: false)
        let session = model.session(for: ref)
        let following = Task { await session.followAsk() }
        defer { following.cancel() }

        try await settle("failure 1") { worker.callCount == 1 && clock.sleepers == 1 }
        try await clock.advance(by: PRSession.askReconnectPause, afterSleepers: 1)
        try await settle("failure 2") { worker.callCount == 2 && clock.sleepers == 1 }
        try await clock.advance(by: PRSession.askPollInterval, afterSleepers: 1)
        try await settle("in backoff sleep") { session.askError == .unreachable && clock.sleepers == 1 }

        worker.replaceScript([.chat(isWorking: false, activity: nil)])
        session.askNetworkReturned()
        await following.value
        #expect(session.askError == nil)
        #expect(worker.callCount == 4)
    }

    @Test func workerRefusalSurfacesImmediatelyWithoutGraceDelay() async throws {
        let worker = ScriptedWorker([
            .fail(PRWorkerError.refused("Ask is not set up on this Worker.")),
            .chat(isWorking: false, activity: nil),
        ])
        let model = makeModel(worker)
        let session = model.session(for: ref)
        let following = Task { await session.followAsk() }
        defer { following.cancel() }

        try await settle("refusal surfaces on first attempt") {
            session.askError == .failed("Ask is not set up on this Worker.")
        }
        try await clock.advance(by: PRSession.askPollWait(afterFailures: 1), afterSleepers: 1)
        await following.value
        #expect(session.askError == nil)
    }

    @Test func backgroundFollowerWakesImmediatelyWhenNetworkReturns() async throws {
        let worker = ScriptedWorker([.fail(URLError(.networkConnectionLost))])
        let model = makeModel(worker, isOnline: false)
        model.followAskAway(ref)
        try await settle("away follower enters backoff sleep") { worker.callCount == 1 && clock.sleepers == 1 }

        worker.replaceScript([.chat(isWorking: false, activity: nil)])
        model.network.update(true)
        try await settle("away follower reconnects immediately on network return") {
            model.askActivities[ref]?.phase == .answered
        }
        #expect(worker.callCount == 2)
    }

    @Test func slowTimeoutsSurfaceUnreachableAfterTwoConsecutiveFailures() async throws {
        let clock = clock
        let calls = Mutex(0)
        let access = PRViewerAccess(baseURL: { URL(string: "https://worker.test")! }, bearer: { "t" }, discard: {})
        let client = PRViewerClient(access: access) { _ in
            calls.withLock { $0 += 1 }
            clock.advance(by: .seconds(5))
            throw URLError(.timedOut)
        }
        let model = PRsModel(client: client, storage: .inMemory(), network: PRNetwork(isOnline: true))
        model.sleep = { try await clock.sleep(for: $0) }
        model.now = { clock.now }

        let session = model.session(for: ref)
        let following = Task { await session.followAsk() }
        defer { following.cancel() }

        try await settle("first slow timeout stays quiet") { calls.withLock { $0 } == 1 && clock.sleepers == 1 }
        #expect(session.askError == nil)

        try await clock.advance(by: PRSession.askReconnectPause, afterSleepers: 1)
        try await settle("second slow timeout past 3s grace surfaces unreachable") {
            session.askError == .unreachable
        }
        #expect(calls.withLock { $0 } == 2)
    }

    @Test func resumingAnIdleSheetBumpsFollowGenerationToRefresh() {
        let worker = ScriptedWorker([.chat(isWorking: false, activity: nil)])
        let model = makeModel(worker)
        let session = model.session(for: ref)
        #expect(session.askFollowGeneration == 0)

        session.askScenePhaseChanged(.background)
        #expect(session.askFollowGeneration == 0)

        session.askScenePhaseChanged(.active)
        #expect(session.askFollowGeneration == 1)
    }
}
