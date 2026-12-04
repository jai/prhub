import Foundation
@testable import PRKit
import PRKitCore
import PRKitTestSupport
import Synchronization
import Testing

/// Adding and removing requested reviewers: wire payloads, candidate filtering, direct handles, optimistic state,
/// in-flight deduplication, error rollback, and team reviewer handling.
@MainActor
struct PRReviewersTests {
    final class Worker: Sendable {
        enum Suggestions { case answers(canEdit: Bool), lacksRoute, fails }

        private struct State {
            var suggestions = Suggestions.answers(canEdit: true)
            var reviewers: [[String: Any]] = [
                ["login": "alice", "avatarUrl": NSNull(), "state": "APPROVED"],
                ["login": "bob", "avatarUrl": NSNull(), "state": "REQUESTED"],
                ["login": "Core Team", "avatarUrl": NSNull(), "state": "REQUESTED", "teamSlug": "core-team"],
            ]
            var writes: [String] = []
            var reads: [String] = []
            var refusal: String?
            var isHolding = false
            var held: [CheckedContinuation<Void, Never>] = []
        }

        private let state = Mutex(State())

        var writes: [String] {
            state.withLock { $0.writes }
        }

        var reads: [String] {
            state.withLock { $0.reads }
        }

        func set(_ suggestions: Suggestions) {
            state.withLock { $0.suggestions = suggestions }
        }

        func refuse(_ words: String?) {
            state.withLock { $0.refusal = words }
        }

        func hold() {
            state.withLock { $0.isHolding = true }
        }

        func release() {
            let held = state.withLock { state in
                state.isHolding = false
                defer { state.held = [] }
                return state.held
            }
            for waiter in held {
                waiter.resume()
            }
        }

        static func detail(
            reviewers: [[String: Any]], author: String = "dan", state prState: String = "open"
        ) throws -> Data {
            var object = try #require(
                JSONSerialization.jsonObject(with: Data(PRTestPayload.detail().utf8)) as? [String: Any]
            )
            object["author"] = ["login": author, "avatarUrl": NSNull()]
            object["state"] = prState
            object["reviewers"] = reviewers
            return try JSONSerialization.data(withJSONObject: object)
        }

        func exchange(_ request: URLRequest) async throws -> (Data, URLResponse) {
            let url = try #require(request.url)
            if url.path().hasSuffix("/reviewers") {
                return reviewersAnswer(url: url)
            }
            guard url.path().hasSuffix("/write") else {
                return answer(404, Data("not found\n".utf8), url: url)
            }
            return try await writeAnswer(request: request, url: url)
        }

        private func answer(_ status: Int, _ body: Data, url: URL) -> (Data, URLResponse) {
            (body, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }

        private func reviewersAnswer(url: URL) -> (Data, URLResponse) {
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "q" }?.value ?? ""
            let mode = state.withLock { state in
                state.reads.append(query)
                return state.suggestions
            }
            switch mode {
            case .lacksRoute: return answer(404, Data("not found\n".utf8), url: url)
            case .fails: return answer(503, Data(), url: url)
            case let .answers(canEdit):
                return answer(200, Data("""
                {"reviewers":[
                  {"login":"alice","name":"Alice Nguyen","avatarUrl":null,"team":false,"recent":true},
                  {"login":"bob","name":"Bob Patel","avatarUrl":null,"team":false,"recent":true},
                  {"login":"carol","name":"Carol Chen","avatarUrl":null,"team":false,"recent":false},
                  {"login":"dan","name":"Dan Author","avatarUrl":null,"team":false,"recent":false},
                  {"login":"core-team","name":"Core Team","avatarUrl":null,"team":true,"recent":false},
                  {"login":"web-team","name":"Web Team","avatarUrl":null,"team":true,"recent":false}
                ],"canEdit":\(canEdit)}
                """.utf8), url: url)
            }
        }

        private func writeAnswer(request: URLRequest, url: URL) async throws -> (Data, URLResponse) {
            let raw = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any] ?? [:]
            let kind = raw["kind"] as? String ?? ""
            let reviewer = raw["reviewer"] as? String ?? ""
            let team = raw["team"] as? Bool ?? false
            let isHolding = state.withLock { state in
                state.writes.append("\(kind) \(reviewer)\(team ? " (team)" : "")")
                return state.isHolding
            }
            if isHolding {
                await waitUntilReleased()
            }
            let updated: Data? = try state.withLock { state in
                if state.refusal != nil {
                    return nil
                }
                applyWrite(kind: kind, reviewer: reviewer, team: team, to: &state.reviewers)
                return try Self.detail(reviewers: state.reviewers)
            }
            guard let updated else {
                let words = state.withLock { $0.refusal ?? "Refused" }
                return answer(422, Data(#"{"error":"\#(words)"}"#.utf8), url: url)
            }
            return answer(200, updated, url: url)
        }

        private func waitUntilReleased() async {
            await withCheckedContinuation { waiter in
                let goesOn = state.withLock { state in
                    guard state.isHolding else {
                        return true
                    }
                    state.held.append(waiter)
                    return false
                }
                if goesOn {
                    waiter.resume()
                }
            }
        }

        private func applyWrite(kind: String, reviewer: String, team: Bool, to reviewers: inout [[String: Any]]) {
            let key = reviewer.lowercased()
            if kind == "reviewer_add" {
                reviewers.removeAll { existing in
                    team
                        ? (existing["teamSlug"] as? String)?.lowercased() == key
                        : (existing["teamSlug"] as? String) == nil
                        && (existing["login"] as? String)?.lowercased() == key
                }
                var entry: [String: Any] = ["login": reviewer, "avatarUrl": NSNull(), "state": "REQUESTED"]
                if team {
                    entry["teamSlug"] = reviewer
                }
                reviewers.append(entry)
            } else if kind == "reviewer_remove" {
                reviewers.removeAll { existing in
                    guard (existing["state"] as? String) == "REQUESTED" else {
                        return false
                    }
                    return team
                        ? (existing["teamSlug"] as? String)?.lowercased() == key
                        : (existing["teamSlug"] as? String) == nil
                        && (existing["login"] as? String)?.lowercased() == key
                }
            }
        }
    }

    private let worker = Worker()
    private let ref = PullRequestRef(repo: "acme/web", number: 412)

    private func session(login: String? = "bob", prState: String = "open") throws -> PRSession {
        let worker = worker
        let access = PRViewerAccess(baseURL: { URL(string: "https://worker.test")! }, bearer: { "t" }, discard: {})
        let client = PRViewerClient(access: access) { try await worker.exchange($0) }
        let model = PRsModel(client: client, storage: .inMemory(), network: PRNetwork(isOnline: true))
        var config = PRKitConfiguration.everything
        config.login = login
        model.featureSource = { config }
        let initial: [[String: Any]] = [
            ["login": "alice", "avatarUrl": NSNull(), "state": "APPROVED"],
            ["login": "bob", "avatarUrl": NSNull(), "state": "REQUESTED"],
            ["login": "Core Team", "avatarUrl": NSNull(), "state": "REQUESTED", "teamSlug": "core-team"],
        ]
        let detail = try PullRequestDetail.decode(Worker.detail(reviewers: initial, state: prState))
        return PRSession(
            ref: ref, title: nil, content: PRContent(detail: detail, document: nil), tappedAt: 0, model: model
        )
    }

    private func payload(_ write: PRWrite) -> [String: AnyHashable]? {
        (try? JSONEncoder().encode(write)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: AnyHashable] }
    }

    @Test func reviewerWritesEncodeCleanlyAndMapToWriteKind() {
        #expect(payload(.reviewerAdd(reviewer: "carol")) == ["kind": "reviewer_add", "reviewer": "carol"])
        #expect(
            payload(.reviewerAdd(reviewer: "web-team", team: true))
                == ["kind": "reviewer_add", "reviewer": "web-team", "team": true]
        )
        #expect(payload(.reviewerRemove(reviewer: "bob")) == ["kind": "reviewer_remove", "reviewer": "bob"])
        #expect(
            payload(.reviewerRemove(reviewer: "core-team", team: true))
                == ["kind": "reviewer_remove", "reviewer": "core-team", "team": true]
        )
        #expect(PRWriteKind(.reviewerAdd(reviewer: "carol")) == .reviewerAdd)
        #expect(PRWriteKind(.reviewerRemove(reviewer: "bob")) == .reviewerRemove)
        #expect(!PRWrite.reviewerAdd(reviewer: "carol").saysWhenQueued)
        #expect(!PRWrite.reviewerRemove(reviewer: "bob").saysWhenQueued)
        #expect(
            PRWrite.reviewerAdd(reviewer: "carol").refusal(on: ref, reason: "Not a collaborator.")
                == "GitHub refused requesting review “carol” on acme/web#412: Not a collaborator."
        )
    }

    @Test func suggestedReviewersExcludeAuthorAndPendingButKeepSubmittedForReRequest() async throws {
        let session = try session()
        await session.loadReviewers()
        let detail = try #require(session.content?.detail)

        let suggestions = session.suggestedReviewers(in: detail, query: "")
        #expect(suggestions.map(\.login) == ["alice", "carol", "web-team"])

        let alice = try #require(suggestions.first { $0.login == "alice" })
        let carol = try #require(suggestions.first { $0.login == "carol" })
        #expect(session.isReRequest(alice, in: detail))
        #expect(!session.isReRequest(carol, in: detail))

        #expect(session.directReviewerHandle(for: "@eve", in: detail, suggestions: suggestions) == "eve")
        #expect(session.directReviewerHandle(for: "dan", in: detail, suggestions: suggestions) == nil, "PR author")
        #expect(session.directReviewerHandle(for: "bob", in: detail, suggestions: suggestions) == nil, "already pending")
        #expect(session.directReviewerHandle(for: "carol", in: detail, suggestions: suggestions) == nil, "already listed")
        #expect(session.directReviewerHandle(for: "bad handle!", in: detail, suggestions: suggestions) == nil)
    }

    @Test func removingPendingUserAndTeamUpdatesOptimisticallyAndRollsBackOnRefusal() async throws {
        let session = try session()
        let detail = try #require(session.content?.detail)
        let bob = try #require(detail.reviewers?.first { $0.login == "bob" })
        let coreTeam = try #require(detail.reviewers?.first { $0.teamSlug == "core-team" })
        let alice = try #require(detail.reviewers?.first { $0.login == "alice" })

        #expect(session.canRemoveReviewer(bob, in: detail))
        #expect(session.canRemoveReviewer(coreTeam, in: detail))
        #expect(!session.canRemoveReviewer(alice, in: detail), "submitted reviews cannot be un-requested")
        #expect(session.removeReviewer(alice) == nil)

        // Hold write to verify optimistic removal & duplicate suppression.
        worker.hold()
        let task = try #require(session.removeReviewer(bob))
        #expect(session.shownReviewers(in: detail).map(\.login) == ["alice", "Core Team"])
        #expect(session.removeReviewer(bob) == nil, "in-flight write deduplicates double-tap")
        worker.release()
        await task.value
        #expect(worker.writes == ["reviewer_remove bob"])
        #expect(try session.shownReviewers(in: #require(session.content?.detail)).map(\.login) == ["alice", "Core Team"])

        // Refusal restores team reviewer and surfaces GitHub's message.
        worker.refuse("Forbidden")
        let refused = try #require(session.removeReviewer(coreTeam))
        await refused.value
        #expect(worker.writes == ["reviewer_remove bob", "reviewer_remove core-team (team)"])
        #expect(try session.shownReviewers(in: #require(session.content?.detail)).map(\.login) == ["alice", "Core Team"])
        #expect(session.reviewerEditing.problem == "Forbidden")
    }

    @Test func addingReRequestingAndDirectHandleWorkAndClosedPRsDisallowEdits() async throws {
        let session = try session()
        await session.loadReviewers()

        // Re-requesting alice moves her from APPROVED to REQUESTED.
        let reRequest = try #require(session.addReviewer(PRRepoReviewers.Reviewer(login: "alice")))
        await reRequest.value
        let afterReRequest = try #require(session.content?.detail)
        #expect(afterReRequest.reviewers?.first { $0.login == "alice" }?.state == "REQUESTED")

        // Direct handle entry strips @ and posts reviewer_add.
        let direct = try #require(session.addReviewer(handle: "  @eve "))
        await direct.value
        #expect(worker.writes == ["reviewer_add alice", "reviewer_add eve"])
        #expect(try session.shownReviewers(in: #require(session.content?.detail)).contains { $0.login == "eve" && $0.isPending })

        // Closed / merged PRs offer no edits.
        let merged = try self.session(prState: "merged")
        let mergedDetail = try #require(merged.content?.detail)
        let pendingOnMerged = try #require(mergedDetail.reviewers?.first { $0.login == "bob" })
        #expect(!merged.offersAddReviewer(in: mergedDetail))
        #expect(!merged.canRemoveReviewer(pendingOnMerged, in: mergedDetail))
    }

    @Test func readOnlyViewerCanStillRemoveOwnPendingRequest() async throws {
        worker.set(.answers(canEdit: false))
        let session = try session(login: "bob")
        await session.loadReviewers()
        let detail = try #require(session.content?.detail)
        let bob = try #require(detail.reviewers?.first { $0.login == "bob" })
        let coreTeam = try #require(detail.reviewers?.first { $0.teamSlug == "core-team" })

        #expect(!session.offersAddReviewer(in: detail))
        #expect(session.canRemoveReviewer(bob, in: detail), "viewer can always remove own review request")
        #expect(!session.canRemoveReviewer(coreTeam, in: detail))
    }

    @Test func sampleSetAppliesReviewerAddAndRemoveCleanly() throws {
        let initial = try Worker.detail(reviewers: [
            ["login": "alice", "avatarUrl": NSNull(), "state": "COMMENTED"],
            ["login": "bob", "avatarUrl": NSNull(), "state": "REQUESTED"],
        ])
        let removed = PRSampleSet.applying(.reviewerRemove(reviewer: "bob"), to: initial, login: "bob")
        let afterRemove = try PullRequestDetail.decode(removed)
        #expect(afterRemove.reviewers?.map { "\($0.login):\($0.state)" } == ["alice:COMMENTED"])

        let addedTeam = PRSampleSet.applying(
            .reviewerAdd(reviewer: "core-team", team: true), to: removed, login: "bob",
            reviewers: PRSampleSet.sampleReviewers
        )
        let afterTeam = try PullRequestDetail.decode(addedTeam)
        #expect(afterTeam.reviewers?.last?.login == "Core Team")
        #expect(afterTeam.reviewers?.last?.teamSlug == "core-team")
        #expect(afterTeam.reviewers?.last?.isPending == true)

        let reRequested = PRSampleSet.applying(
            .reviewerAdd(reviewer: "alice"), to: addedTeam, login: "bob",
            reviewers: PRSampleSet.sampleReviewers
        )
        let afterReRequest = try PullRequestDetail.decode(reRequested)
        #expect(afterReRequest.reviewers?.filter { $0.login == "alice" }.map(\.state) == ["REQUESTED"])
    }
}
