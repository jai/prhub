import PRKitCore
import PRKitDesign
import SwiftUI

/// How far the read of a PR's suggested reviewers has got.
enum PRReviewersLoad: Equatable, Sendable {
    case notRead
    case reading
    case ready(PRRepoReviewers)
    /// The Worker has no reviewers route, or no such PR.
    case unavailable
    case failed(String)
}

/// A PR's reviewers while they are being changed: suggested collaborators/teams, the picker state, and optimistic
/// adds/removals that the PR's detail does not show yet.
struct PRReviewerEditing: Equatable, Sendable {
    var load = PRReviewersLoad.notRead
    var isShowing = false
    /// Server-side search results for `searchQuery`, when non-empty.
    var searchQuery = ""
    var searchResults: [PRRepoReviewers.Reviewer]?
    var isSearching = false
    /// Reviewers optimistically requested before GitHub responds.
    var optimisticAdds: [PullRequestDetail.Reviewer] = []
    /// Reviewer `id`s optimistically removed before GitHub responds.
    var optimisticRemovals: Set<String> = []
    /// Reviewer `id`s whose write GitHub has not answered yet.
    var sending: Set<String> = []
    /// GitHub's words for the reviewer change it refused last.
    var problem: String?
}

extension PRsModel {
    /// Suggested reviewers for the PR. Samples answer locally; real PRs query the Worker.
    func repoReviewers(for ref: PullRequestRef, query: String? = nil) async throws -> PRRepoReviewers {
        if let samples {
            guard samples.answersOnPhone else {
                throw PRWorkerError.notFound
            }
            let base = samples.repoReviewers
            let needle = query?.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingPrefix("@") ?? ""
            guard !needle.isEmpty else {
                return base
            }
            let filtered = base.reviewers.filter { candidate in
                candidate.login.localizedCaseInsensitiveContains(needle)
                    || candidate.name?.localizedCaseInsensitiveContains(needle) == true
            }
            return PRRepoReviewers(reviewers: filtered, canEdit: base.canEdit)
        }
        return try await client.reviewers(for: ref, query: query)
    }
}

/// Adding and removing requested reviewers on a PR: optimistic UI, in-flight deduplication, and clean rollback on
/// GitHub refusal.
extension PRSession {
    /// Whether the PR is open (or draft) so reviewers can be modified.
    func isOpenForReviewers(_ detail: PullRequestDetail) -> Bool {
        detail.state != "merged" && detail.state != "closed" && !isMerged
    }

    /// Whether the Add reviewer control should be offered on this PR.
    func offersAddReviewer(in detail: PullRequestDetail) -> Bool {
        guard isOpenForReviewers(detail) else {
            return false
        }
        switch reviewerEditing.load {
        case .unavailable: return false
        case let .ready(repo): return repo.canEdit
        case .notRead, .reading, .failed: return true
        }
    }

    /// Whether a specific reviewer row can be removed: only pending (`REQUESTED`) rows on an open PR.
    /// Even without repo triage/write access, a user can always remove their own pending review request.
    func canRemoveReviewer(_ person: PullRequestDetail.Reviewer, in detail: PullRequestDetail) -> Bool {
        guard person.isPending, isOpenForReviewers(detail) else {
            return false
        }
        let isSelf = !person.isTeam && isViewerLogin(person.login)
        switch reviewerEditing.load {
        case .unavailable: return isSelf
        case let .ready(repo): return repo.canEdit || isSelf
        case .notRead, .reading, .failed: return true
        }
    }

    /// Whether a reviewer's write is currently in flight.
    func isSendingReviewer(_ id: String) -> Bool {
        reviewerEditing.sending.contains(id)
    }

    /// True when `login` matches the signed-in viewer's GitHub login.
    func isViewerLogin(_ login: String) -> Bool {
        guard let viewer = model.configuration.login, !viewer.isEmpty else {
            return false
        }
        return viewer.caseInsensitiveCompare(login) == .orderedSame
    }

    /// The PR's reviewers as the Reviews card draws them: GitHub's without optimistic removals, with optimistic adds
    /// replacing any prior submitted review by the same user (as GitHub does on re-request).
    func shownReviewers(in detail: PullRequestDetail) -> [PullRequestDetail.Reviewer] {
        let removed = reviewerEditing.optimisticRemovals
        let added = reviewerEditing.optimisticAdds
        let addedIDs = Set(added.map(\.id))
        var shown = (detail.reviewers ?? []).filter { reviewer in
            if reviewer.isPending, removed.contains(reviewer.id) {
                return false
            }
            if addedIDs.contains(reviewer.id) {
                return false
            }
            return true
        }
        shown.append(contentsOf: added)
        return shown
    }

    /// Suggested candidates for the Add reviewer picker, filtered by `query`, excluding the PR author and already
    /// pending reviewers, while keeping people who already reviewed so they can be re-requested.
    func suggestedReviewers(in detail: PullRequestDetail, query: String) -> [PRRepoReviewers.Reviewer] {
        let trimmed = Self.normalizedHandle(query)
        let pool: [PRRepoReviewers.Reviewer]
        if !trimmed.isEmpty, trimmed.caseInsensitiveCompare(reviewerEditing.searchQuery) == .orderedSame,
           let remote = reviewerEditing.searchResults
        {
            pool = remote
        } else if case let .ready(repo) = reviewerEditing.load {
            pool = repo.reviewers
        } else {
            pool = []
        }

        let authorKey = detail.author?.login.lowercased()
        let pendingIDs = Set(shownReviewers(in: detail).filter(\.isPending).map(\.id))

        return pool.filter { candidate in
            if !candidate.team, candidate.login.lowercased() == authorKey {
                return false
            }
            if pendingIDs.contains(candidate.id) {
                return false
            }
            if trimmed.isEmpty {
                return true
            }
            return candidate.login.localizedCaseInsensitiveContains(trimmed)
                || candidate.name?.localizedCaseInsensitiveContains(trimmed) == true
        }
    }

    /// True when this candidate has already submitted a review on the PR (so adding them is a re-request).
    func isReRequest(_ candidate: PRRepoReviewers.Reviewer, in detail: PullRequestDetail) -> Bool {
        guard !candidate.team else {
            return false
        }
        return shownReviewers(in: detail).contains {
            !$0.isTeam && !$0.isPending && $0.login.caseInsensitiveCompare(candidate.login) == .orderedSame
        }
    }

    /// A direct-entry handle row when the user typed a valid GitHub login that isn't the author, already pending,
    /// or already exact-matched in `suggestions`.
    func directReviewerHandle(
        for query: String, in detail: PullRequestDetail, suggestions: [PRRepoReviewers.Reviewer]
    ) -> String? {
        let handle = Self.normalizedHandle(query)
        guard Self.isValidGitHubHandle(handle) else {
            return nil
        }
        if let author = detail.author?.login, author.caseInsensitiveCompare(handle) == .orderedSame {
            return nil
        }
        let pendingIDs = Set(shownReviewers(in: detail).filter(\.isPending).map(\.id))
        if pendingIDs.contains(handle.lowercased()) {
            return nil
        }
        if suggestions.contains(where: { !$0.team && $0.login.caseInsensitiveCompare(handle) == .orderedSame }) {
            return nil
        }
        return handle
    }

    func openReviewers() {
        withAnimation(AppMotion.fold) {
            reviewerEditing.isShowing = true
            reviewerEditing.problem = nil
        }
        Task { await loadReviewers() }
    }

    func closeReviewers() {
        PRPlatform.endEditing()
        withAnimation(AppMotion.fold) { reviewerEditing.isShowing = false }
    }

    func loadReviewers(retry: Bool = false) async {
        switch reviewerEditing.load {
        case .notRead: break
        case .failed where retry: break
        case .reading, .ready, .unavailable, .failed: return
        }
        reviewerEditing.load = .reading
        let next: PRReviewersLoad
        do {
            next = try await .ready(model.repoReviewers(for: ref))
        } catch PRWorkerError.notFound, PRWorkerError.unreachable {
            next = .unavailable
        } catch {
            next = .failed(error.localizedDescription)
        }
        withAnimation(AppMotion.swap) { reviewerEditing.load = next }
    }

    /// Performs a server-side search against `GET …/reviewers?q=` for larger repos where the first 100 assignable
    /// users may not contain the handle being searched.
    func searchReviewers(query: String) async {
        let normalized = Self.normalizedHandle(query)
        guard normalized.count >= 2, model.samples == nil, model.network.isOnline else {
            reviewerEditing.searchQuery = ""
            reviewerEditing.searchResults = nil
            reviewerEditing.isSearching = false
            return
        }
        if case .unavailable = reviewerEditing.load {
            return
        }
        reviewerEditing.isSearching = true
        defer { reviewerEditing.isSearching = false }
        do {
            let result = try await model.repoReviewers(for: ref, query: normalized)
            guard !Task.isCancelled else {
                return
            }
            reviewerEditing.searchQuery = normalized
            reviewerEditing.searchResults = result.reviewers
        } catch {
            // Keep instant client-side filtering and direct-handle entry working even if remote search fails.
        }
    }

    /// Requests review from a collaborator, team, or typed GitHub handle: shown at once, then posted to GitHub.
    @discardableResult
    func addReviewer(_ candidate: PRRepoReviewers.Reviewer) -> Task<Void, Never>? {
        let target = candidate.login
        let optimistic = PullRequestDetail.Reviewer(
            login: candidate.displayName,
            avatarUrl: candidate.avatarUrl,
            state: "REQUESTED",
            teamSlug: candidate.team ? candidate.login : nil
        )
        let id = optimistic.id
        guard !reviewerEditing.sending.contains(id) else {
            return nil
        }
        withAnimation(AppMotion.fold) {
            reviewerEditing.optimisticRemovals.remove(id)
            reviewerEditing.optimisticAdds.removeAll { $0.id == id }
            reviewerEditing.optimisticAdds.append(optimistic)
            reviewerEditing.sending.insert(id)
            reviewerEditing.problem = nil
        }
        if !folds.isFlipped("reviewers") {
            folds.toggle("reviewers")
        }
        let write = PRWrite.reviewerAdd(reviewer: target, team: candidate.team)
        return Task {
            do {
                let outcome = try await model.write(write, to: ref)
                if let detail = outcome.posted {
                    rebuildRows(detail: detail)
                    withAnimation(AppMotion.fold) {
                        reviewerEditing.sending.remove(id)
                        reviewerEditing.optimisticAdds.removeAll { $0.id == id }
                        notice = model.writeNotice
                    }
                } else {
                    reviewerEditing.sending.remove(id)
                }
            } catch {
                withAnimation(AppMotion.fold) {
                    reviewerEditing.sending.remove(id)
                    reviewerEditing.optimisticAdds.removeAll { $0.id == id }
                    reviewerEditing.problem = error.localizedDescription
                }
            }
        }
    }

    /// Requests review from a directly typed GitHub login.
    @discardableResult
    func addReviewer(handle: String) -> Task<Void, Never>? {
        let clean = Self.normalizedHandle(handle)
        guard Self.isValidGitHubHandle(clean) else {
            return nil
        }
        return addReviewer(PRRepoReviewers.Reviewer(login: clean))
    }

    /// Removes a pending requested reviewer (person or team): removed optimistically, restored with GitHub's words
    /// if refused.
    @discardableResult
    func removeReviewer(_ person: PullRequestDetail.Reviewer) -> Task<Void, Never>? {
        guard person.isPending else {
            return nil
        }
        let id = person.id
        guard !reviewerEditing.sending.contains(id) else {
            return nil
        }
        withAnimation(AppMotion.fold) {
            reviewerEditing.optimisticAdds.removeAll { $0.id == id }
            reviewerEditing.optimisticRemovals.insert(id)
            reviewerEditing.sending.insert(id)
            reviewerEditing.problem = nil
        }
        let write = PRWrite.reviewerRemove(reviewer: person.requestTarget, team: person.isTeam)
        return Task {
            do {
                let outcome = try await model.write(write, to: ref)
                if let detail = outcome.posted {
                    rebuildRows(detail: detail)
                    withAnimation(AppMotion.fold) {
                        reviewerEditing.sending.remove(id)
                        reviewerEditing.optimisticRemovals.remove(id)
                        notice = model.writeNotice
                    }
                } else {
                    reviewerEditing.sending.remove(id)
                }
            } catch {
                withAnimation(AppMotion.fold) {
                    reviewerEditing.sending.remove(id)
                    reviewerEditing.optimisticRemovals.remove(id)
                    reviewerEditing.problem = error.localizedDescription
                }
            }
        }
    }

    static func normalizedHandle(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasPrefix("@") {
            trimmed.removeFirst()
        }
        return trimmed
    }

    static func isValidGitHubHandle(_ handle: String) -> Bool {
        guard !handle.isEmpty, handle.count <= 39,
              let first = handle.first, let last = handle.last,
              first.isASCII && (first.isLetter || first.isNumber),
              last.isASCII && (last.isLetter || last.isNumber)
        else {
            return false
        }
        return handle.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }
}
