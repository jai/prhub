import DurableNetworking
import Foundation

public enum PRReviewEvent: String, Sendable {
    case approve = "APPROVE"
    case requestChanges = "REQUEST_CHANGES"
    case comment = "COMMENT"
}

public enum PRDiffSide: String, Codable, Hashable, Sendable {
    case left = "LEFT"
    case right = "RIGHT"
}

/// Something Jai says on a PR, posted as him: each case carries what GitHub needs for it, and nothing else
/// (`worker/src/write-input.ts`).
public enum PRWrite: Encodable, Sendable {
    case comment(body: String)
    case review(PRReviewEvent, body: String, commit: String, comments: [PRDraftComment])
    case line(path: String, line: Int, side: PRDiffSide, body: String, commit: String)
    case reply(thread: String, body: String)
    case resolve(thread: String, resolved: Bool)
    case viewed(pullRequest: String, path: String, viewed: Bool)
    case updateBranch(commit: String)
    case removeRequest
    /// `task` is the task's words as the phone drew them, so a late copy can't tick another.
    case checkbox(index: Int, checked: Bool, task: String?)
    /// `base` is the description he started from, so a late copy can't undo a newer edit.
    case editBody(String, base: String?)
    case merge(method: String, commit: String)
    /// A comment added to the person's pending review on GitHub, which starts one where there is none. `line` nil puts
    /// it on the whole file. `pullRequest` is GitHub's id of the PR (`PullRequestDetail.id`).
    case pendingAdd(pullRequest: String, path: String, line: Int?, side: PRDiffSide, body: String)
    /// New words for a comment of the pending review, by GitHub's id of it.
    case pendingEdit(comment: String, body: String)
    case pendingDelete(comment: String)
    /// Submits the pending review with these words, its comments with it. With none it posts a review with no comments.
    case pendingSubmit(PRReviewEvent, body: String)
    /// Throws the pending review away, its comments with it.
    case pendingDiscard
    /// One of the repo's labels put on the PR, by its name.
    case labelAdd(name: String)
    /// A label taken off the PR.
    case labelRemove(name: String)
    /// Requests review from a GitHub user login (or team slug when `team` is true).
    case reviewerAdd(reviewer: String, team: Bool = false)
    /// Removes a pending review request for a GitHub user login (or team slug when `team` is true).
    case reviewerRemove(reviewer: String, team: Bool = false)

    /// A draft as GitHub takes it: its id is the phone's own.
    private struct ReviewComment: Encodable {
        let path: String
        let line: Int
        let side: String
        let body: String
    }

    /// The JSON the Worker reads. What a case doesn't set stays out of it.
    private struct Payload: Encodable {
        let kind: String
        var body: String?
        var event: String?
        var commit: String?
        var path: String?
        var line: Int?
        var side: String?
        var thread: String?
        var resolved: Bool?
        var comments: [ReviewComment]?
        var pullRequest: String?
        var viewed: Bool?
        var index: Int?
        var checked: Bool?
        var method: String?
        var task: String?
        var base: String?
        var comment: String?
        var file: Bool?
        var name: String?
        var reviewer: String?
        var team: Bool?
    }

    private var payload: Payload {
        switch self {
        case let .comment(body):
            Payload(kind: "comment", body: body)
        case let .review(event, body, commit, comments):
            Payload(
                kind: "review", body: body, event: event.rawValue, commit: commit,
                comments: comments.map {
                    ReviewComment(path: $0.path, line: $0.line, side: $0.side.rawValue, body: $0.body)
                }
            )
        case let .line(path, line, side, body, commit):
            Payload(kind: "line", body: body, commit: commit, path: path, line: line, side: side.rawValue)
        case let .reply(thread, body):
            Payload(kind: "reply", body: body, thread: thread)
        case let .resolve(thread, resolved):
            Payload(kind: "resolve", thread: thread, resolved: resolved)
        case let .viewed(pullRequest, path, viewed):
            Payload(kind: "viewed", path: path, pullRequest: pullRequest, viewed: viewed)
        case let .updateBranch(commit):
            Payload(kind: "update_branch", commit: commit)
        case .removeRequest:
            Payload(kind: "remove_request")
        case let .checkbox(index, checked, task):
            Payload(kind: "checkbox", index: index, checked: checked, task: task)
        case let .editBody(body, base):
            Payload(kind: "edit_body", body: body, base: base)
        case let .merge(method, commit):
            Payload(kind: "merge", commit: commit, method: method)
        case let .pendingAdd(pullRequest, path, line?, side, body):
            Payload(kind: "pending_add", body: body, path: path, line: line, side: side.rawValue, pullRequest: pullRequest)
        case let .pendingAdd(pullRequest, path, nil, _, body):
            Payload(kind: "pending_add", body: body, path: path, pullRequest: pullRequest, file: true)
        case let .pendingEdit(comment, body):
            Payload(kind: "pending_edit", body: body, comment: comment)
        case let .pendingDelete(comment):
            Payload(kind: "pending_delete", comment: comment)
        case let .pendingSubmit(event, body):
            Payload(kind: "pending_submit", body: body, event: event.rawValue)
        case .pendingDiscard:
            Payload(kind: "pending_discard")
        case let .labelAdd(name):
            Payload(kind: "label_add", name: name)
        case let .labelRemove(name):
            Payload(kind: "label_remove", name: name)
        case let .reviewerAdd(reviewer, team):
            Payload(kind: "reviewer_add", reviewer: reviewer, team: team ? true : nil)
        case let .reviewerRemove(reviewer, team):
            Payload(kind: "reviewer_remove", reviewer: reviewer, team: team ? true : nil)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        try payload.encode(to: encoder)
    }
}

/// Where a `PRViewerClient` sends its requests and the bearer it sends: the host's to give (`PRKitHost`). Agent
/// Pager's: Jai's pr-viewer Worker with the token its Pager Worker hands out. PRHub's: the pr-worker it paired with, from
/// the Keychain, with its own device secret as the bearer (docs/api.md) — and nothing at all before it has
/// paired.
public struct PRViewerAccess: Sendable {
    /// Read per request; `nil` until PRHub has paired.
    public let baseURL: @Sendable () -> URL?
    public let bearer: @Sendable () async throws -> String
    /// After a `401`.
    public let discard: @Sendable () async -> Void
    /// The opted-in account at send time, including when an outbox item is retried.
    let reviewDiagnostics: @Sendable () async -> String?

    public init(
        baseURL: @escaping @Sendable () -> URL?, bearer: @escaping @Sendable () async throws -> String,
        discard: @escaping @Sendable () async -> Void,
        reviewDiagnostics: @escaping @Sendable () async -> String? = { nil }
    ) {
        self.baseURL = baseURL
        self.bearer = bearer
        self.discard = discard
        self.reviewDiagnostics = reviewDiagnostics
    }
}

/// The pr-viewer Worker (`pr-worker/`): Jai's, in a different Cloudflare account from the Pager Worker, or PRHub's own
/// pr-worker, as `PRViewerAccess` says. The transport is the host's (DurableNetworking): PRKit never makes a request of
/// its own. Nothing here repeats a request that isn't safe to: a review or a comment must not land twice.
public struct PRViewerClient: Sendable {
    /// One request, once: the host's transport, or a test's stand-in.
    private let exchange: @Sendable (URLRequest) async throws -> (Data, URLResponse)
    public let access: PRViewerAccess
    /// Where each failed request goes (`reporting`); nil reports nothing.
    private var reporter: PRFailureReporter?

    /// Over the host's transport: in an app, `URLSessionTransport` (it waits for a network while someone is looking
    /// at the app).
    public init(access: PRViewerAccess, transport: any HTTPTransport) {
        self.access = access
        exchange = { request in
            try await transport.send(request)
        }
    }

    /// Over `exchange` in place of a transport: a test's Worker.
    public init(
        access: PRViewerAccess, exchange: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)
    ) {
        self.access = access
        self.exchange = exchange
    }

    /// This client, with each failed request told to `report`: its area, and its status or why there was none. A
    /// request is one try: a caller that tries again reports again, but each area's kind of failure at most once a
    /// minute (`PRFailureReporter`). Not sent: a phone that isn't paired, a cancelled request, a 2xx.
    public func reporting(
        now: @escaping @Sendable () -> Date = { .now },
        _ report: @escaping @Sendable (PRRequestArea, PRRequestFailure) -> Void
    ) -> PRViewerClient {
        var client = self
        client.reporter = PRFailureReporter(now: now, report: report)
        return client
    }

    /// A failed try of `path`, to the reporter. Callers outside the client (an outbox's own request) report theirs.
    public func reportFailure(path: String, _ failure: PRRequestFailure) {
        reporter?.failed(PRRequestArea(path: path), failure)
    }

    public struct List: Decodable, Sendable {
        public let prs: [PullRequestRow]
        // swiftlint:disable:next identifier_name
        public let synced_at: Double
    }

    public func pullRequests() async throws -> List {
        try decode(List.self, from: await get(path: "prs"), path: "prs")
    }

    public struct Merged: Decodable, Sendable {
        public let prs: [PullRequestRow]
    }

    /// The last 50 merged PRs Jai wrote, or reviewed, newest merge first. Read from GitHub each time: they are kept
    /// nowhere.
    public func mergedPullRequests(reviewed: Bool) async throws -> [PullRequestRow] {
        try decode(
            Merged.self, from: await get(path: "prs/merged", query: reviewed ? ["of": "reviewed"] : [:]),
            path: "prs/merged"
        ).prs
    }

    /// Queries the user's D1 FTS5 PR search index (`GET /prs/search`).
    public func searchPullRequests(
        query: String, state: PRSearchFilter = .all, repo: String? = nil, limit: Int = 30
    ) async throws -> PRSearchResponse {
        var params: [String: String] = ["limit": String(limit)]
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            params["q"] = trimmed
        }
        if let value = state.queryValue {
            params["state"] = value
        }
        if let repo, !repo.isEmpty {
            params["repo"] = repo
        }
        return try await decode(
            PRSearchResponse.self, from: get(path: "prs/search", query: params), path: "prs/search"
        )
    }

    /// Triggers a rate-limit-aware backfill of the user's D1 PR search index (`POST /prs/search/sync`).
    public func syncPullRequestSearch(force: Bool = false) async throws -> PRSearchSyncResponse {
        let path = "prs/search/sync"
        var request = try await authorized(path: path, query: force ? ["force": "1"] : [:])
        request.httpMethod = "POST"
        let (data, response) = try await fetch(request, path: path)
        try await check(response, body: data, path: path)
        return try decode(PRSearchSyncResponse.self, from: data, path: path)
    }

    public func diff(_ row: PullRequestRow) async throws -> Data {
        try await get(path: "prs/\(row.repo)/\(row.number)/diff", query: ["revision": row.revision])
    }

    /// One file's text at the PR's head commit, its bytes as GitHub has them: what the diff's hunks leave out is read
    /// from it. The Worker's own refusals come back as `PRFileProblem`. Those are answers, not failures, so they
    /// are not reported.
    public func file(path filePath: String, head: String, for ref: PullRequestRef) async throws -> Data {
        let path = "prs/\(ref.repo)/\(ref.number)/file"
        var request = try await authorized(path: path, query: ["path": filePath, "head": head])
        // A `+` in a query is read as a space, and a file's name may have one (`PRSession+Diff.swift`).
        if let url = request.url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacing("+", with: "%2B")
            request.url = parts.url ?? url
        }
        let (data, response) = try await fetch(request, path: path)
        if let problem = PRFileProblem(status: (response as? HTTPURLResponse)?.statusCode ?? 0, body: data) {
            throw problem
        }
        try await check(response, body: data, path: path)
        return data
    }

    public func detail(_ row: PullRequestRow) async throws -> Data {
        try await get(path: "prs/\(row.repo)/\(row.number)/detail", query: ["version": row.detail])
    }

    public func keyLines(_ row: PullRequestRow, context: Int) async throws -> Data? {
        try await aiAnswer(
            path: "prs/\(row.repo)/\(row.number)/key-lines", head: row.head, context: context, retry: false
        )
    }

    public enum KeyLinesStatus: Sendable {
        case idle
        case generating
        case finished(Data)
        case notConfigured
    }

    /// Only observes the Worker's job. The older `/key-lines` route can create a job on a cache miss.
    public func keyLinesStatus(for ref: PullRequestRef, head: String) async throws -> KeyLinesStatus {
        let path = "prs/\(ref.repo)/\(ref.number)/key-lines-status"
        let (data, response) = try await fetch(authorized(path: path, query: ["head": head]), path: path)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 404, 204: return .idle
        case 202: return .generating
        case 412: return .notConfigured
        default:
            try await check(response, body: data, path: path)
            return .finished(data)
        }
    }

    /// Nil while the Worker's job is running: a model call takes longer than a request may.
    public func aiAnswer(path: String, head: String, context: Int, retry: Bool) async throws -> Data? {
        var query = ["head": head, "context": String(context)]
        query["retry"] = retry ? "1" : nil
        let (data, response) = try await fetch(authorized(path: path, query: query), path: path)
        try await check(response, body: data, path: path)
        return (response as? HTTPURLResponse)?.statusCode == 202 ? nil : data
    }

    /// Structured AI check for whether updates addressed the viewer's standing change request. Nil on 202 while running.
    public func changeRequestCheck(
        for ref: PullRequestRef, head: String, checkKey: String,
        requestedAt: String? = nil, reRequestedAt: String? = nil, retry: Bool = false
    ) async throws -> Data? {
        let path = "prs/\(ref.repo)/\(ref.number)/change-request-check"
        var query = ["head": head, "key": checkKey]
        query["requestedAt"] = requestedAt
        query["reRequestedAt"] = reRequestedAt
        query["retry"] = retry ? "1" : nil
        let (data, response) = try await fetch(authorized(path: path, query: query), path: path)
        try await check(response, body: data, path: path)
        return (response as? HTTPURLResponse)?.statusCode == 202 ? nil : data
    }

    public func liveDiff(_ ref: PullRequestRef) async throws -> Data {
        try await get(path: "prs/\(ref.repo)/\(ref.number)/diff")
    }

    public func liveDetail(_ ref: PullRequestRef) async throws -> Data {
        try await get(path: "prs/\(ref.repo)/\(ref.number)/detail")
    }

    /// The labels the PR's repo has, and whether the person may change the PR's (`GET …/labels`). A Worker older than
    /// the route answers a `404` with no words of its own, which is thrown as `PRWorkerError.unreachable`.
    public func labels(for ref: PullRequestRef) async throws -> PRRepoLabels {
        let path = "prs/\(ref.repo)/\(ref.number)/labels"
        return try decode(PRRepoLabels.self, from: await get(path: path), path: path)
    }

    /// Suggested reviewers for the PR and whether the viewer may edit its reviewers (`GET …/reviewers[?q=…]`).
    public func reviewers(for ref: PullRequestRef, query: String? = nil) async throws -> PRRepoReviewers {
        let path = "prs/\(ref.repo)/\(ref.number)/reviewers"
        let trimmed = query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let params = trimmed.isEmpty ? [:] : ["q": trimmed]
        return try decode(PRRepoReviewers.self, from: await get(path: path, query: params), path: path)
    }

    /// GitHub's refusal comes back in its own words, and otherwise the PR as it now stands, or, for a review submit
    /// that asks for it (`answersOnConfirmation`), `{"confirmed": true}` once GitHub has it.
    public func write(_ write: PRWrite, to ref: PullRequestRef) async throws -> Data {
        let path = "prs/\(ref.repo)/\(ref.number)/write"
        var request = try await authorized(path: path, query: [:])
        request.httpMethod = "POST"
        let body = try JSONEncoder().encode(write)
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        Self.askConfirmation(for: body, on: &request)
        let (data, response) = try await fetch(request, path: path)
        try await check(response, body: data, path: path)
        return data
    }

    /// One try of an outbox item (`WriteOutbox`): its body already carries its `client_ref`.
    public func outboxRequest(path: String, body: Data) async throws -> URLRequest {
        var request = try await authorized(path: path, query: [:])
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if path.hasSuffix("/write") {
            Self.askConfirmation(for: body, on: &request)
        }
        return request
    }

    /// The header that asks the Worker to answer once GitHub has the write, before it reads the PR back (docs/api.md).
    public static let answerHeader = "X-PRHub-Answer"

    /// A review submit whose screen needs nothing back but GitHub's yes (jai/prhub#109): a pending review's submit,
    /// whose comments are on GitHub already, or a review with no line comments. A review with line comments, and every
    /// other write, keeps the PR's detail as its answer: the screen shows what it sent from it (the comments posted,
    /// pending comments' IDs, labels, reviewers). An older Worker ignores the header and answers the detail.
    public static func answersOnConfirmation(_ body: Data) -> Bool {
        guard let fields = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            return false
        }
        switch fields["kind"] as? String {
        case "pending_submit": return true
        case "review": return (fields["comments"] as? [Any])?.isEmpty ?? true
        default: return false
        }
    }

    private static func askConfirmation(for body: Data, on request: inout URLRequest) {
        if answersOnConfirmation(body) {
            request.setValue("confirmed", forHTTPHeaderField: answerHeader)
        }
    }

    /// GitHub's refusal in its own words, as the Worker passes it on, else what the status means.
    public static func refusal(status: Int, body: Data) -> String {
        PRWorkerError(status: status, body: body).localizedDescription
    }

    /// The conversation on this PR with its AI agent; empty until the first question.
    public func askChat(_ ref: PullRequestRef) async throws -> PRAskChat {
        let path = "prs/\(ref.repo)/\(ref.number)/ask"
        return try await decode(PRAskChat.self, from: get(path: path), path: path)
    }

    /// The chat as it was read, with the Worker's answer as it came, for a screen that keeps the last one on the device.
    public struct AskRead: Sendable {
        public let chat: PRAskChat
        public let data: Data
        /// What the next read waits for a change from; nil from a Worker that can't hold a read, which is polled.
        public let version: String?
    }

    /// `askChat`. With `version`, the last read's, the Worker holds the read while the chat stays as it was, up to
    /// `askHeldSeconds`: nil then, with nothing new.
    public func readAsk(_ ref: PullRequestRef, after version: String? = nil) async throws -> AskRead? {
        let path = "prs/\(ref.repo)/\(ref.number)/ask"
        let query = version.map { ["version": $0, "wait": String(Self.askHeldSeconds)] } ?? [:]
        let (data, response) = try await fetch(authorized(path: path, query: query), path: path)
        try await check(response, body: data, path: path)
        let answer = response as? HTTPURLResponse
        if version != nil, answer?.statusCode == 204 {
            return nil
        }
        return try AskRead(
            chat: decode(PRAskChat.self, from: data, path: path), data: data,
            version: answer?.value(forHTTPHeaderField: "Ask-Version")
        )
    }

    /// The Worker's own longest hold (`ask-held.ts`): under the 15 seconds the apps' transports give a request.
    static let askHeldSeconds = 10

    /// Once: a retry after a timeout could ask twice. The agent's answer comes through `askChat`.
    public func ask(_ question: PRAskQuestion, about ref: PullRequestRef) async throws -> PRAskChat {
        let path = "prs/\(ref.repo)/\(ref.number)/ask"
        var request = try await authorized(path: path, query: [:])
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(question)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await fetch(request, path: path)
        try await check(response, body: data, path: path)
        return try decode(PRAskChat.self, from: data, path: path)
    }

    /// Jai's yes to a Linear comment an answer proposed: the Worker posts it with his Linear key, once. The chat comes
    /// back with the card posted, or failed with Linear's reason.
    public func postAskLinear(message: String, index: Int, about ref: PullRequestRef) async throws -> PRAskChat {
        struct Body: Encodable, Sendable {
            let message: String
            let index: Int
        }
        return try await send("prs/\(ref.repo)/\(ref.number)/ask/linear", Body(message: message, index: index), as: PRAskChat.self)
    }

    /// A read of any route on the Worker, decoded.
    public func read<Answer: Decodable>(
        _ path: String, query: [String: String] = [:], as type: Answer.Type
    ) async throws -> Answer {
        try decode(type, from: await get(path: path, query: query), path: path)
    }

    /// A GET's answer as the Worker sent it, for a host that keeps it; a refusal comes back in the Worker's words.
    public func readData(_ path: String, query: [String: String] = [:]) async throws -> Data {
        try await get(path: path, query: query)
    }

    /// A POST whose answer is decoded, and whose refusal comes back in the Worker's words.
    public func send<Answer: Decodable>(_ path: String, _ body: some Encodable & Sendable, as type: Answer.Type) async throws
        -> Answer
    {
        var request = try await authorized(path: path, query: [:])
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await fetch(request, path: path)
        try await check(response, body: data, path: path)
        return try decode(type, from: data, path: path)
    }

    public func post(_ path: String, _ body: some Encodable & Sendable) async throws {
        var request = try await authorized(path: path, query: [:])
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await fetch(request, path: path)
        try await check(response, body: data, path: path)
    }

    /// A `DELETE` of any route on the Worker.
    public func delete(_ path: String) async throws {
        var request = try await authorized(path: path, query: [:])
        request.httpMethod = "DELETE"
        let (data, response) = try await fetch(request, path: path)
        try await check(response, body: data, path: path)
    }

    private func authorized(path: String, query: [String: String]) async throws -> URLRequest {
        guard let base = access.baseURL() else {
            throw PRWorkerError.notPaired
        }
        let items = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        let url = base.appending(path: path, directoryHint: .notDirectory).appending(queryItems: items)
        var request = URLRequest(url: url)
        try request.setValue("Bearer \(await access.bearer())", forHTTPHeaderField: "Authorization")
        if path.hasPrefix("prs/"), path.hasSuffix("/write") || path.hasSuffix("/approval-event"),
           let account = await access.reviewDiagnostics()
        {
            request.setValue(account, forHTTPHeaderField: "X-PRHub-Review-Diagnostics")
        }
        return request
    }

    /// One try: a failure of the connection itself is reported here, a refusal by `check`.
    private func fetch(_ request: URLRequest, path: String) async throws -> (Data, URLResponse) {
        do {
            return try await exchange(request)
        } catch {
            if let failure = PRRequestFailure(transport: error) {
                reportFailure(path: path, failure)
            }
            throw error
        }
    }

    private func get(path: String, query: [String: String] = [:]) async throws -> Data {
        let (data, response) = try await fetch(authorized(path: path, query: query), path: path)
        try await check(response, body: data, path: path)
        return data
    }

    /// A refusal in the Worker's words where its body has them (`{"error": "…"}`), else what the status means.
    private func check(_ response: URLResponse, body: Data, path: String) async throws {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200 ..< 300).contains(status) else {
            reportFailure(path: path, .status(status))
            if status == 401 {
                await access.discard()
            }
            throw PRWorkerError(status: status, body: body, area: PRRequestArea(path: path))
        }
    }

    /// An answer this app can't read is a failure of its own kind: for one decoded outside the client too (an AI
    /// answer, a mirrored file), so it is reported as `unreadable` under its route.
    public func decode<Answer: Decodable>(_ type: Answer.Type, from data: Data, path: String) throws -> Answer {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            reportFailure(path: path, .unreadable)
            throw error
        }
    }
}
