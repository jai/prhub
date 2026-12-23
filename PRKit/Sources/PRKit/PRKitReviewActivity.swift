import Foundation
import PRKitCore

/// The user's review activity, for a host that needs to follow up on an Ask.
public enum PRKitReviewActivity: Equatable, Sendable {
    case asked(PullRequestRef, Date)
    case acted(PullRequestRef)
    case observed(PullRequestRef, Date)
    case listed([PullRequestRow])
    case refreshed([PullRequestRow])

    @concurrent static func reviewDate(_ detail: PullRequestDetail, _ login: String) async -> Date? {
        detail.latestReviewActivity(by: login)
    }
}

typealias ReviewActivityLookup = @Sendable (PullRequestDetail, String) async -> Date?

private extension PRJaiReview {
    var countsForAskFollowup: Bool {
        switch self {
        case .approved, .changesRequested, .commented: true
        case .dismissed, .pending: false
        }
    }
}

extension PullRequestDetail {
    /// Published comments and submitted reviews only. Pending review comments are in the detail's separate pending review.
    func latestReviewActivity(by login: String) -> Date? {
        let isViewer = { (author: Author?) in author?.login.caseInsensitiveCompare(login) == .orderedSame }
        let submitted = reviews.nodes.compactMap { review -> Date? in
            guard isViewer(review.author), PRJaiReview(rawValue: review.state.lowercased())?.countsForAskFollowup == true else {
                return nil
            }
            return review.submittedAt
        }
        let posted = comments.nodes + reviewThreads.nodes.flatMap(\.comments.nodes)
        return (submitted + posted.filter { isViewer($0.author) }.map(\.createdAt)).max()
    }
}

extension PullRequestRow {
    var latestReviewActivity: Date? {
        guard let state = status?.jaiReview, PRJaiReview(rawValue: state)?.countsForAskFollowup == true,
              let date = status?.jaiReviewedAt
        else {
            return nil
        }
        return (try? Date(date, strategy: .iso8601))
            ?? (try? Date(date, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
    }
}

extension PRsModel {
    /// The PR is already ready to open. Review observation may finish later, without changing its timings or navigation.
    func noteObservedReview(_ detail: PullRequestDetail, for ref: PullRequestRef, generation: Int) {
        guard generation == reviewActivityGeneration, needsReviewObservation(ref) else { return }
        Task { [weak self] in
            guard let self, generation == reviewActivityGeneration, needsReviewObservation(ref), let login = configuration.login,
                  let activity = await reviewActivityLookup(detail, login), generation == reviewActivityGeneration,
                  needsReviewObservation(ref)
            else {
                return
            }
            onReviewActivity(.observed(ref, activity))
        }
    }

    func noteReviewList(_ activity: PRKitReviewActivity) {
        if needsReviewObservation(nil) {
            onReviewActivity(activity)
        }
    }

    func latestReviewActivity(
        for refs: [PullRequestRef], in refreshed: [PullRequestRow], includeDetails: Bool = true
    ) async -> [PullRequestRef: Date] {
        await ReviewActivityReader.latest(
            for: refs, in: refreshed, files: mirror.files, login: configuration.login, includeDetails: includeDetails
        )
    }

    func noteReminderReview(_ write: PRWrite, to ref: PullRequestRef) {
        guard needsReviewObservation(ref) else { return }
        switch PRWriteKind(write) {
        case .approve, .requestChanges, .review, .comment, .line, .reply, .removeRequest:
            onReviewActivity(.acted(ref))
        default:
            break
        }
    }
}

private enum ReviewActivityReader {
    /// File reads, JSON decoding and the scan of published comments are outside the main actor.
    @concurrent static func latest(
        for refs: [PullRequestRef], in refreshed: [PullRequestRow], files: any PRFileStore, login: String?, includeDetails: Bool
    ) async -> [PullRequestRef: Date] {
        var activities: [PullRequestRef: Date] = [:]
        for ref in refs {
            guard let row = refreshed.first(where: {
                $0.number == ref.number && $0.repo.caseInsensitiveCompare(ref.repo) == .orderedSame
            }) else {
                continue
            }
            let detail = includeDetails && login != nil ? files.read(row.detailFileName).flatMap { try? PullRequestDetail.decode($0) } : nil
            let detailDate = login.flatMap { detail?.latestReviewActivity(by: $0) }
            activities[ref] = [row.latestReviewActivity, detailDate].compactMap { $0 }.max()
        }
        return activities
    }
}
