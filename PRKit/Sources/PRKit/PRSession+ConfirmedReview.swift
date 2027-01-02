import Foundation
import PRKitCore

/// A PR screen's one wait for a confirmed review's row (jai/prhub#234): a new one ends the one before, and it ends when
/// the PR is no longer on screen.
@MainActor
final class PRReviewFollow {
    private(set) var task: Task<Void, Never>?
    var isDescriptionOnScreen = false

    func start(_ work: @escaping @MainActor () async -> Void) {
        task?.cancel()
        task = Task { await work() }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}

extension PRSession {
    typealias ReviewSettle = @MainActor (PRReviewToast.Phase, PullRequestDetail?) -> Void

    /// `settle`, and then, for a review GitHub confirmed with no detail back (jai/prhub#234), the open PR follows its
    /// row until the Worker's stored copy holds the review: the review `write`, sent now, that is not one of
    /// `knownIDs` (`PRReviewToast.postedReview`). That copy then goes on screen, so the timeline shows the review without
    /// the PR being opened again: the one the sync saved, else the Worker's, never GitHub's. Nothing changes if no copy
    /// has it in time, if the PR is not listed, or if the screen already shows it.
    func followingConfirmed(_ write: PRWrite, knownIDs: Set<String>, _ settle: @escaping ReviewSettle) -> ReviewSettle {
        let sentAt = Date.now
        return { [weak self] phase, detail in
            settle(phase, detail)
            guard phase == .done, detail == nil, let self, model.listedRow(ref) != nil else {
                return
            }
            let login = model.configuration.login
            followConfirmedReview { detail in
                PRReviewToast.postedReview(write, in: detail, knownIDs: knownIDs, since: sentAt, login: login) != nil
            }
        }
    }

    private func followConfirmedReview(until holdsReview: @escaping (PullRequestDetail) -> Bool) {
        reviewFollow.start { [weak self, model, ref] in
            _ = await model.followConfirmedReview(ref) { [weak self] row in
                guard let self, let stored = await storedContent(at: row), holdsReview(stored.detail) else {
                    return false
                }
                if let shown = content, !holdsReview(shown.detail), !Task.isCancelled {
                    swapInNewer(stored)
                }
                return true
            }
        }
    }

    /// The PR at `row`'s version: the copy the sync saved, else the Worker's stored one. Nil if neither can be read.
    private func storedContent(at row: PullRequestRow) async -> PRContent? {
        if let saved = model.localContent(row) {
            return saved
        }
        return try? await model.fetch(ref, row: row).content
    }

    /// The newer copy, over the one on screen: `newer` at its version, or nil for GitHub now. A failure leaves the older
    /// copy up: the next sync brings the new one.
    func refresh(to newer: PullRequestRow?) async {
        guard let fetched = try? await model.fetch(ref, row: newer), case .ready = state else {
            return
        }
        swapIn(fetched.content)
    }

    func descriptionAppeared() {
        hasShownDescription = true
        reviewFollow.isDescriptionOnScreen = true
    }

    /// The PR's page left the screen: a confirmed review's wait ends with it, unless the PR's diff took its place.
    func descriptionDisappeared() {
        reviewFollow.isDescriptionOnScreen = false
        if !isDiffOnScreen {
            reviewFollow.stop()
        }
    }
}
