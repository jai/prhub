import Foundation

/// A pull request's place in an open PR stack in its repository.
///
/// The Worker resolves the full open-PR branch graph per repo, so disjoint visible members of the same stack
/// (e.g. #2 and #4 of 4) share one deterministic `id` and know their base-first `position` out of `total`.
public struct PullRequestStack: Codable, Hashable, Sendable {
    public let id: String
    /// 1-based base-first order in the full open-PR stack (1 = bottom PR).
    public let position: Int
    /// Total number of open PRs in this stack across the repository.
    public let total: Int

    public init(id: String, position: Int, total: Int) {
        self.id = id
        self.position = position
        self.total = total
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(String.self, forKey: .id)
        let position = try container.decode(Int.self, forKey: .position)
        let total = try container.decode(Int.self, forKey: .total)
        guard !id.isEmpty, position >= 1, total >= 2, position <= total else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath, debugDescription: "Invalid PullRequestStack bounds"
            ))
        }
        self.id = id
        self.position = position
        self.total = total
    }

    /// Label for a standalone visible stack member, e.g. `"Stack 2 of 4"`.
    public var badgeText: String {
        "Stack \(position) of \(total)"
    }

    /// Compact position label inside a grouped stack container, e.g. `"2 of 4"`.
    public var shortPositionText: String {
        "\(position) of \(total)"
    }
}

/// One row of the PRs tab, as `GET /prs` on the pr-viewer Worker answers it.
public struct PullRequestRow: Codable, Hashable, Identifiable, Sendable {
    public let repo: String
    public let number: Int
    public let title: String
    public let head: String
    public let revision: String
    public let diff: DiffAvailability
    /// The version of the description and comments. It moves with any activity on the PR.
    public let detail: String
    /// Absent only in a list saved before statuses existed. The Worker lists open PRs alone.
    public let status: Status?
    /// The context key lines are ready at for this head. Nil until they are.
    public var keyLines: Int?
    /// The Worker queued background key lines for this head. The status route confirms whether the job is still active.
    public var keyLinesQueued: Bool?
    /// The Linear ticket the row shows, as Linear has it. Absent without one, and from a Worker older than it.
    public var ticket: PRListTicket?
    /// Every ticket the row shows, `ticket` first: each its title names that Linear has. Absent from a Worker older
    /// than it, and then the row shows `ticket` alone.
    public var tickets: [PRListTicket]?
    /// Open-PR stack membership across the repo, when this PR belongs to a stack of size >= 2. Absent from older Workers.
    public var stack: PullRequestStack?
    /// ISO-8601 timestamp of the latest Ask AI chat activity on this PR, when the viewer has sent at least one Ask
    /// message. Absent when there is no Ask chat or from older Workers.
    public var askChatAt: String?

    public init(
        repo: String, number: Int, title: String, head: String, revision: String, diff: DiffAvailability,
        detail: String, status: Status?, keyLines: Int? = nil, ticket: PRListTicket? = nil,
        tickets: [PRListTicket]? = nil, stack: PullRequestStack? = nil, askChatAt: String? = nil,
        keyLinesQueued: Bool? = nil
    ) {
        self.repo = repo
        self.number = number
        self.title = title
        self.head = head
        self.revision = revision
        self.diff = diff
        self.detail = detail
        self.status = status
        self.keyLines = keyLines
        self.keyLinesQueued = keyLinesQueued
        self.ticket = ticket
        self.tickets = tickets
        self.stack = stack
        self.askChatAt = askChatAt
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        repo = try container.decode(String.self, forKey: .repo)
        number = try container.decode(Int.self, forKey: .number)
        title = try container.decode(String.self, forKey: .title)
        head = try container.decode(String.self, forKey: .head)
        revision = try container.decode(String.self, forKey: .revision)
        diff = try container.decode(DiffAvailability.self, forKey: .diff)
        detail = try container.decode(String.self, forKey: .detail)
        status = try container.decodeIfPresent(Status.self, forKey: .status)
        keyLines = try container.decodeIfPresent(Int.self, forKey: .keyLines)
        keyLinesQueued = try container.decodeIfPresent(Bool.self, forKey: .keyLinesQueued)
        ticket = try container.decodeIfPresent(PRListTicket.self, forKey: .ticket)
        tickets = try container.decodeIfPresent([PRListTicket].self, forKey: .tickets)
        stack = try? container.decodeIfPresent(PullRequestStack.self, forKey: .stack)
        askChatAt = try container.decodeIfPresent(String.self, forKey: .askChatAt)
    }

    public struct Status: Codable, Hashable, Sendable {
        public let list: String?
        public let author: String?
        public let checks: String
        public let review: String
        public let merge: String
        /// Absent in a list saved before the Worker sent them.
        public let jaiReview: String?
        public let jaiReviewedAt: String?
        /// When review was last asked of Jai himself, on the review list only. Absent from a Worker older than it.
        public var requestedAt: String?
        /// When Jai's review is due, on the review list only. Absent from a Worker older than the SLA.
        public var reviewDueAt: String?
        /// On a merged row only.
        public var mergedAt: String?
        /// On a bot's PR with someone behind it: the human it was opened for, as the detail's `requestedBy` has them
        /// (its Linear ticket's owner first). Absent on a person's PR, and from a Worker older than it.
        public var requestedBy: PRListPerson?
        /// With `requestedBy`, the agent Linear delegated the ticket to: its name and picture there. Absent without a
        /// delegation.
        public var agent: PRListPerson?
        /// Viewer's standing `CHANGES_REQUESTED` state, re-request metadata, and latest AI check summary. Absent when
        /// the viewer is not blocking an open PR or on older Workers.
        public var changeRequest: PRChangeRequestInfo?

        public init(
            list: String?, author: String?, checks: String, review: String, merge: String, jaiReview: String?,
            jaiReviewedAt: String?, requestedAt: String? = nil, reviewDueAt: String? = nil, mergedAt: String? = nil,
            requestedBy: PRListPerson? = nil, agent: PRListPerson? = nil, changeRequest: PRChangeRequestInfo? = nil
        ) {
            self.list = list
            self.author = author
            self.checks = checks
            self.review = review
            self.merge = merge
            self.jaiReview = jaiReview
            self.jaiReviewedAt = jaiReviewedAt
            self.requestedAt = requestedAt
            self.reviewDueAt = reviewDueAt
            self.mergedAt = mergedAt
            self.requestedBy = requestedBy
            self.agent = agent
            self.changeRequest = changeRequest
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            list = try container.decodeIfPresent(String.self, forKey: .list)
            author = try container.decodeIfPresent(String.self, forKey: .author)
            checks = try container.decode(String.self, forKey: .checks)
            review = try container.decode(String.self, forKey: .review)
            merge = try container.decode(String.self, forKey: .merge)
            jaiReview = try container.decodeIfPresent(String.self, forKey: .jaiReview)
            jaiReviewedAt = try container.decodeIfPresent(String.self, forKey: .jaiReviewedAt)
            requestedAt = try container.decodeIfPresent(String.self, forKey: .requestedAt)
            reviewDueAt = try container.decodeIfPresent(String.self, forKey: .reviewDueAt)
            mergedAt = try container.decodeIfPresent(String.self, forKey: .mergedAt)
            requestedBy = try container.decodeIfPresent(PRListPerson.self, forKey: .requestedBy)
            agent = try container.decodeIfPresent(PRListPerson.self, forKey: .agent)
            changeRequest = try? container.decodeIfPresent(PRChangeRequestInfo.self, forKey: .changeRequest)
        }

        /// This status with what is given changed.
        public func with(
            list: String? = nil, review: String? = nil, mergedAt: String? = nil,
            changeRequest: PRChangeRequestInfo?? = nil
        ) -> Status {
            Status(
                list: list ?? self.list, author: author, checks: checks, review: review ?? self.review, merge: merge,
                jaiReview: jaiReview, jaiReviewedAt: jaiReviewedAt, requestedAt: requestedAt, reviewDueAt: reviewDueAt,
                mergedAt: mergedAt ?? self.mergedAt, requestedBy: requestedBy, agent: agent,
                changeRequest: changeRequest ?? self.changeRequest
            )
        }
    }

    /// GitHub refuses a diff over 300 files or 20,000 lines.
    public enum DiffAvailability: String, Codable, Hashable, Sendable {
        case ready, pending
        case tooLarge = "too_large"
    }

    /// This row with another status, and everything else as it was.
    public func with(_ status: Status) -> PullRequestRow {
        PullRequestRow(
            repo: repo, number: number, title: title, head: head, revision: revision, diff: diff, detail: detail,
            status: status, keyLines: keyLines, ticket: ticket, tickets: tickets, stack: stack, askChatAt: askChatAt,
            keyLinesQueued: keyLinesQueued
        )
    }

    /// This row at another version of its detail, and everything else as it was.
    public func with(detail version: String) -> PullRequestRow {
        PullRequestRow(
            repo: repo, number: number, title: title, head: head, revision: revision, diff: diff, detail: version,
            status: status, keyLines: keyLines, ticket: ticket, tickets: tickets, stack: stack, askChatAt: askChatAt,
            keyLinesQueued: keyLinesQueued
        )
    }

    /// This row with Ask AI activity at `isoDate`, keeping whichever timestamp is newer.
    public func withAskChat(at isoDate: String) -> PullRequestRow {
        let next: String = if let existing = askChatAt, let existingDate = askChatDate,
                              let candidate = try? Date(isoDate, strategy: .iso8601), existingDate >= candidate
        {
            existing
        } else {
            isoDate
        }
        return PullRequestRow(
            repo: repo, number: number, title: title, head: head, revision: revision, diff: diff, detail: detail,
            status: status, keyLines: keyLines, ticket: ticket, tickets: tickets, stack: stack, askChatAt: next,
            keyLinesQueued: keyLinesQueued
        )
    }

    public var id: String {
        "\(repo)#\(number)"
    }

    public var hasDiff: Bool {
        diff != .tooLarge
    }

    public var hasAskChat: Bool {
        askChatAt != nil
    }

    public var askChatDate: Date? {
        askChatAt.flatMap { try? Date($0, strategy: .iso8601) }
    }

    /// True when the PR's review decision or the viewer's own standing review is approved.
    public var isApproved: Bool {
        status?.review == "approved" || status?.jaiReview == "approved"
    }

    /// Open, unapproved PR where the viewer has sent at least one Ask AI message.
    public var isActiveReview: Bool {
        !isMerged && !isApproved && hasAskChat
    }

    public var isReviewRequest: Bool {
        status?.list == "review"
    }

    /// Jai answered this review. The row stays on the review list, greyed as read, until the PR closes.
    public var isAnswered: Bool {
        status?.list == "reviewed"
    }

    public var isMerged: Bool {
        status?.list == "merged"
    }

    public var reviewRequestedAt: Date? {
        isReviewRequest ? status?.requestedAt.flatMap { try? Date($0, strategy: .iso8601) } : nil
    }

    /// The Worker's due time, else one day of the phone's own working week from the request (`ReviewWeek.local`).
    public var reviewDue: Date? {
        guard isReviewRequest else {
            return nil
        }
        if let due = status?.reviewDueAt.flatMap({ try? Date($0, strategy: .iso8601) }) {
            return due
        }
        return reviewRequestedAt.flatMap { ReviewWeek.local.dueAt(requestedAt: $0) }
    }

    public func isPastSLA(now: Date) -> Bool {
        reviewDue.map { $0 <= now } ?? false
    }

    /// Asked to review again, with his own change request still holding the merge: the first thing on his list.
    public var isWaitingOnJaisChangeRequest: Bool {
        isReviewRequest && status?.jaiReview == "changes_requested"
    }

    public var org: String {
        String(repo.prefix { $0 != "/" })
    }

    /// This PR as Agents → Lists holds one, so both screens draw it with `PrListBlock`. The Worker lists open PRs.
    public var listPullRequest: PRListPullRequest {
        typealias Marked = PullRequestStatus
        let marked = Marked(
            repo: repo, number: number, url: "https://github.com/\(repo)/pull/\(number)", title: title,
            state: isMerged ? .merged : .open,
            checks: status.flatMap { Marked.Checks(rawValue: $0.checks) },
            merge: status.flatMap { Marked.Merge(rawValue: $0.merge) },
            review: status.flatMap { Marked.Review(rawValue: $0.review) }
        )
        return PRListPullRequest(
            status: marked, author: status?.author, requestedBy: status?.requestedBy, agent: status?.agent,
            jaiReview: status?.jaiReview.flatMap(PRJaiReview.init(rawValue:)),
            jaiReviewedAt: status?.jaiReviewedAt.flatMap { try? Date($0, strategy: .iso8601) },
            jaiReviewRequested: isReviewRequest, found: true, isAnswered: isAnswered, reviewDueAt: reviewDue,
            stack: stack, changeRequest: status?.changeRequest
        )
    }

    private var fileStem: String {
        "\(repo.replacing("/", with: "__"))__\(number)"
    }

    public var diffFileName: String {
        "\(fileStem)__\(revision).diff"
    }

    public var detailFileName: String {
        "\(fileStem)__\(detail.replacing(":", with: "-")).json"
    }

    /// `v4`: answers with the AI slop check (docs/api.md, "AI slop"). A file kept before it is read again.
    public var keyLinesFileName: String? {
        keyLines.map { "\(fileStem)__\(head)__keylines-v4-\($0).json" }
    }

    /// Cached full change-request AI check JSON on disk, populated once the Worker's row reports `ready`.
    public var changeRequestCheckFileName: String? {
        guard let changeRequest = status?.changeRequest, changeRequest.reRequested,
              let key = changeRequest.checkKey, changeRequest.check?.status == .ready
        else {
            return nil
        }
        return "\(fileStem)__\(head)__change-request-v1-\(key).json"
    }
}
