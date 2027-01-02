import Foundation
import PRKitCore

/// How an action of the user's went (`PRKitEvent`): done, saved on the phone and still going, or failed and why. A
/// closed set, so a report of one carries none of GitHub's, the model's or the user's words.
public enum PRActionOutcome: Equatable, Hashable, Sendable {
    case done
    /// Saved on the phone (the host's outbox): it goes on by itself.
    case queued
    case failed(PRActionFailure)

    /// What became of a write, or of a question to the PR's AI.
    init(_ outcome: PRWriteOutcome) {
        switch outcome {
        case .posted, .confirmed: self = .done
        case .queued: self = .queued
        }
    }

    /// Nil for no failure at all: the screen left and cancelled it.
    init?(error: any Error) {
        guard let failure = PRActionFailure(error) else {
            return nil
        }
        self = .failed(failure)
    }
}

/// Why an action failed, from the error alone: the request's own failure, the Worker's status as `PRWorkerError` reads
/// it, or the phone's refusal before anything was sent. Never the error's words.
public enum PRActionFailure: String, CaseIterable, Sendable {
    case offline, timeout, network
    /// An answer this app could not read.
    case unreadable
    /// `401`.
    case signedOut = "signed_out"
    /// `404`, `410`: the PR, or what was asked for, isn't there.
    case notFound = "not_found"
    /// `406`, `413`.
    case tooLarge = "too_large"
    /// `400`, `422`: the Worker couldn't read what the phone sent.
    case badRequest = "bad_request"
    /// `429`.
    case rateLimited = "rate_limited"
    /// `5xx`.
    case unavailable
    /// A status this app doesn't know.
    case unexpected
    /// Refused in the Worker's own words: GitHub's for a write, the model's for an AI answer, Linear's for a comment.
    case refused
    /// The PR moved on to a newer commit than the one asked about.
    case moved
    /// Refused on the phone before anything was sent: no Worker yet, a sample PR, a PR not loaded yet.
    case local
    case other

    /// Nil for a cancelled request.
    public init?(_ error: any Error) {
        switch error {
        case let error as URLError:
            switch PRRequestFailure(transport: error) {
            case nil: return nil
            case .offline: self = .offline
            case .timeout: self = .timeout
            case .status, .network: self = .network
            case .unreadable: self = .unreadable
            }
        case is CancellationError: return nil
        case let error as PRWorkerError: self.init(error)
        case is DecodingError: self = .unreadable
        case is PRLocalRefusal, is SamplesPostNothing: self = .local
        case is PRAIHeadMoved: self = .moved
        default: self = .other
        }
    }

    init(_ error: PRWorkerError) {
        self = switch error {
        case .notPaired: .local
        case .signedOut: .signedOut
        case .notFound, .unreachable: .notFound
        case .tooLarge: .tooLarge
        case .unreadableRequest: .badRequest
        case .limited: .rateLimited
        case .unavailable: .unavailable
        case .unexpected: .unexpected
        case .refused: .refused
        }
    }
}

/// A write of the user's, by what it does on GitHub (`PRKitEvent.wrote`).
public enum PRWriteKind: String, CaseIterable, Sendable {
    case comment
    /// A comment on one line, posted now.
    case line
    case reply
    case approve
    case requestChanges = "request_changes"
    /// A review that only comments, with or without line comments.
    case review
    case resolve, reopen
    case viewed, unviewed
    case updateBranch = "update_branch"
    /// Leaving a review request: the list's swipe.
    case removeRequest = "remove_request"
    case checkbox
    /// Saving the description, typed or rewritten by the model.
    case editBody = "edit_body"
    case merge
    /// A comment added to the pending review on GitHub, changed there, or removed from it.
    case pendingAdd = "pending_add"
    case pendingEdit = "pending_edit"
    case pendingDelete = "pending_delete"
    case pendingDiscard = "pending_discard"
    /// A label put on the PR, or taken off it.
    case labelAdd = "label_add"
    case labelRemove = "label_remove"
    /// A reviewer requested on the PR, or removed from requested reviewers.
    case reviewerAdd = "reviewer_add"
    case reviewerRemove = "reviewer_remove"

    public init(_ write: PRWrite) {
        self = switch write {
        case .comment: .comment
        case .line: .line
        case .reply: .reply
        case .review(.approve, _, _, _): .approve
        case .review(.requestChanges, _, _, _): .requestChanges
        case .review(.comment, _, _, _): .review
        case let .resolve(_, resolved): resolved ? .resolve : .reopen
        case let .viewed(_, _, viewed): viewed ? .viewed : .unviewed
        case .updateBranch: .updateBranch
        case .removeRequest: .removeRequest
        case .checkbox: .checkbox
        case .editBody: .editBody
        case .merge: .merge
        case .pendingAdd, .pendingEdit, .pendingDelete, .pendingSubmit, .pendingDiscard: Self.pending(write)
        case .labelAdd, .labelRemove, .reviewerAdd, .reviewerRemove: Self.metadata(write)
        }
    }

    /// A label or reviewer write.
    private static func metadata(_ write: PRWrite) -> PRWriteKind {
        switch write {
        case .labelAdd: .labelAdd
        case .labelRemove: .labelRemove
        case .reviewerAdd: .reviewerAdd
        default: .reviewerRemove
        }
    }

    /// A write to the pending review, by what it does. Its submit is the review it posts.
    private static func pending(_ write: PRWrite) -> PRWriteKind {
        switch write {
        case .pendingAdd: .pendingAdd
        case .pendingEdit: .pendingEdit
        case .pendingDelete: .pendingDelete
        case let .pendingSubmit(event, _): PRWriteKind(.review(event, body: "", commit: "", comments: []))
        default: .pendingDiscard
        }
    }
}

/// An answer of the Worker's model (`PRKitEvent.aiAnswered`), by its route.
public enum PRAIKind: String, CaseIterable, Sendable {
    /// Key lines, with the PR's summary and its AI slop check.
    case keyLines = "key_lines"
    /// Re-requested change-request check.
    case changeRequestCheck = "change_request_check"
    /// The description, rewritten.
    case rewrite

    init?(route: String) {
        switch route {
        case "key-lines": self = .keyLines
        case "change-request-check": self = .changeRequestCheck
        case "rewrite": self = .rewrite
        default: return nil
        }
    }
}

/// What asked a question of the PR's AI (`PRKitEvent.askSent`).
public enum PRAskOrigin: String, CaseIterable, Sendable {
    /// Words typed in the Ask sheet, about the whole PR.
    case typed
    /// Words typed about one line.
    case typedLine = "typed_line"
    /// A key line's Explain.
    case explainLine = "explain_line"
    /// The description's Explain this PR (its ? button).
    case explainPR = "explain_pr"
    /// Retry on a question that could not go, or got no answer.
    case retry
}

/// What was done with a review the AI drafted (`PRKitEvent.askReviewUsed`).
public enum PRAskReviewUse: String, CaseIterable, Sendable {
    case addedToDrafts = "added_to_drafts"
    case posted
}
