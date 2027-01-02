import Foundation
import os
import PRKitCore

/// The confirmed reviews the model follows, one per PR, and the screens that show what a follow finds (jai/prhub#234).
@MainActor
final class PRReviewFollows {
    private struct Running {
        let id: UUID
        let submittedAt: Date
        let task: Task<Void, Never>
    }

    private struct Screen {
        weak var session: PRSession?
    }

    private var running: [PullRequestRef: Running] = [:]
    private var screens: [PullRequestRef: [Screen]] = [:]

    /// `work` for a review sent at `submittedAt`, in place of the PR's running follow, unless that one is for a newer
    /// review: its copy will hold this one too. False when it did not start.
    @discardableResult
    func start(_ ref: PullRequestRef, submittedAt: Date, _ work: @escaping @MainActor () async -> Void) -> Bool {
        if let current = running[ref], current.submittedAt > submittedAt {
            return false
        }
        running[ref]?.task.cancel()
        let id = UUID()
        let task = Task { [weak self] in
            await work()
            if self?.running[ref]?.id == id {
                self?.running[ref] = nil
            }
        }
        running[ref] = Running(id: id, submittedAt: submittedAt, task: task)
        return true
    }

    /// A disconnect: no follow goes on into the next Worker's copies, and no screen from before hears one.
    func cancelAll() {
        for follow in running.values {
            follow.task.cancel()
        }
        running = [:]
        screens = [:]
    }

    func isFollowing(_ ref: PullRequestRef) -> Bool {
        running[ref] != nil
    }

    /// A screen showing the PR: it hears what a follow finds while it lives, whether or not it is still on screen.
    func watch(_ ref: PullRequestRef, _ session: PRSession) {
        let live = (screens[ref] ?? []).filter { $0.session != nil && $0.session !== session }
        screens[ref] = live + [Screen(session: session)]
    }

    func sessions(on ref: PullRequestRef) -> [PRSession] {
        (screens[ref] ?? []).compactMap(\.session)
    }
}

extension PRsModel {
    /// The list reads a follow makes when no sync moves the row first, and the gap between them. The Worker's read-back
    /// takes a median 3.4 s and at most about 7 s (jai/prhub#234).
    static let followReads = 5
    static let followGap: Duration = .seconds(2)
    /// How long a follow looks at new versions of the row at all: its reads, and a little more for the last one's sync.
    static let followDeadline: Duration = followGap * followReads + .seconds(10)
    /// How far GitHub's time for the review may be before the phone's time of sending: device clocks drift, and the
    /// review not known before, by you, of its event, is already the one sent.
    static let followClockSkew: TimeInterval = 10 * 60
    private static let followLog = Logger(subsystem: "PRKit", category: "review-follow")

    /// The PR's row as the list has it now, on an open list or a merged page. Repos match whatever their case.
    func listedRow(_ ref: PullRequestRef) -> PullRequestRow? {
        let isThisPR = { (row: PullRequestRow) in
            row.number == ref.number && row.repo.caseInsensitiveCompare(ref.repo) == .orderedSame
        }
        return rows.first(where: isThisPR) ?? merged.values.joined().first(where: isThisPR)
    }

    /// A review GitHub confirmed with no detail back, sent from a screen or answered late through the outbox: the model
    /// follows the PR's row until the Worker's stored copy holds it, whether or not any screen is open, so the list and
    /// the copy saved on the phone come to have it. Each screen showing the PR then shows that copy. A PR not listed is
    /// not followed.
    func followConfirmedReview(_ toast: PRReviewToast) {
        let ref = toast.ref
        guard listedRow(ref) != nil else {
            return
        }
        let login = configuration.login
        // A pending review keeps its id when it is submitted: a copy still showing it as pending is from before.
        let submittedPending = pendingSync.submittedReview(on: ref)
        let holdsReview = { (detail: PullRequestDetail) in
            if case let .review(pending) = detail.pendingReview, pending.id == submittedPending {
                return false
            }
            return PRReviewToast.postedReview(
                toast.write, in: detail, knownIDs: toast.knownIDs, since: toast.submittedAt, login: login,
                clockSkew: Self.followClockSkew
            ) != nil
        }
        // A direct answer comes before the Worker's read-back, so the row as it is now cannot hold the review. A late
        // outbox answer can come after it.
        let start = toast.job == nil ? listedRow(ref) : nil
        reviewControl.follows.start(ref, submittedAt: toast.submittedAt) { [weak self] in
            _ = await self?.followConfirmedReview(ref, from: start) { [weak self] row in
                guard let self, let stored = await storedContent(at: row), holdsReview(stored.detail) else {
                    return false
                }
                for session in reviewControl.follows.sessions(on: ref) {
                    session.showStored(stored, holdsReview: holdsReview)
                }
                return true
            }
        }
    }

    /// Each version of the PR's row the list comes to after `from` (from the one it has now, without it) goes to
    /// `holdsReview` until one has the review, once the Worker's read-back has stored it. Any sync can move the row (a push, a pull); failing that, the
    /// list is read up to `followReads` times, `followGap` apart: the Worker's index, never GitHub. It stops at
    /// `followDeadline` however often the row moves. False when no version had it in time, or the task was cancelled.
    /// Logged as counts only.
    func followConfirmedReview(
        _ ref: PullRequestRef, from start: PullRequestRow? = nil, holdsReview: (PullRequestRow) async -> Bool
    ) async -> Bool {
        let deadline = now() + Self.followDeadline
        var seen = start?.detail
        var reads = 0
        var found = false
        defer {
            Self.followLog.info("followed reads=\(reads, privacy: .public) found=\(found, privacy: .public)")
        }
        while !Task.isCancelled {
            // A row that moved is looked at even at the deadline: after a suspension, or on the last turn.
            if let row = listedRow(ref), row.detail != seen {
                seen = row.detail
                if await holdsReview(row) {
                    found = true
                    return true
                }
            }
            guard now() < deadline, reads < Self.followReads, (try? await sleep(Self.followGap)) != nil,
                  !Task.isCancelled
            else {
                return false
            }
            // A sync moved the row while this waited: look at it before reading the list again.
            if listedRow(ref)?.detail != seen {
                continue
            }
            reads += 1
            _ = await refresh(.reviewFollow)
        }
        return false
    }

    /// The PR at `row`'s version: the copy the sync saved, else the Worker's stored one. Nil if neither can be read.
    private func storedContent(at row: PullRequestRow) async -> PRContent? {
        if let saved = localContent(row) {
            return saved
        }
        return try? await fetch(PullRequestRef(repo: row.repo, number: row.number), row: row).content
    }
}
