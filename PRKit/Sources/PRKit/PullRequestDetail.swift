import Foundation
import PRKitCore
import PRKitDesign

/// A PR's description, status and conversation, as the Worker stores them (`Detail` in worker/src/github.ts).
public struct PullRequestDetail: Decodable, Sendable {
    public struct Nodes<Item: Decodable & Sendable>: Decodable, Sendable {
        public let nodes: [Item]
    }

    public struct Author: Decodable, Sendable {
        public let login: String
        public let avatarUrl: String?
        /// The name on their GitHub profile: absent for a bot, an unset name, or a detail stored before the Worker read
        /// it.
        public let name: String?

        public init(login: String, avatarUrl: String?, name: String? = nil) {
            self.login = login
            self.avatarUrl = avatarUrl
            self.name = name
        }
    }

    /// The human a bot opened the PR for, as the Worker found them (docs/api.md, "Rows and details"): a login where
    /// one is known, a name where only that is.
    public struct RequestedBy: Decodable, Sendable {
        public let login: String?
        public let name: String?
        public let avatarUrl: String?
        /// `body`, `linear`, `co_author` or `assignee`: where the Worker read it.
        public let source: String
    }

    public struct Comment: Decodable, Identifiable, Sendable {
        public let id: String
        /// GitHub's number for it, as a link to it names it (`#issuecomment-…`, `#discussion_r…`). Absent in a detail
        /// stored before the Worker read it.
        public let databaseId: Int?
        public let author: Author?
        public let body: String
        public let createdAt: Date
    }

    public struct Review: Decodable, Identifiable, Sendable {
        public let id: String
        /// GitHub's number for it, as `#pullrequestreview-…` names it. Absent in a detail stored before the Worker read it.
        public let databaseId: Int?
        public let author: Author?
        public let state: String
        public let body: String
        public let submittedAt: Date?
    }

    public struct Thread: Decodable, Identifiable, Sendable {
        public let id: String
        public let isResolved: Bool
        /// Absent in a detail stored before these were read.
        public let isOutdated: Bool?
        public let viewerCanResolve: Bool?
        public let viewerCanUnresolve: Bool?
        public let path: String
        public let line: Int?
        public let diffSide: String
        public let comments: Nodes<Comment>
    }

    public struct Label: Decodable, Identifiable, Sendable {
        public let name: String
        public let color: String

        public var id: String {
            name
        }
    }

    public struct Check: Decodable, Identifiable, Sendable {
        public let name: String
        public let state: String
        public let url: String?
        /// GitHub holds the merge for this check. Absent in a detail saved before the Worker said.
        public let required: Bool?
        /// The Actions workflow that ran it: null for a commit status, absent in a detail saved before the Worker said.
        public var workflow: String?

        public var id: String {
            "\(workflow ?? "")\n\(name)\(url ?? "")"
        }
    }

    /// PolicyBot's status on the head, where the repo uses it: the real gate, not GitHub's `reviewDecision`.
    public struct Policy: Decodable, Sendable {
        public let state: String
        public let description: String?
        public let url: String?
        /// GitHub holds the merge for it. Absent in a detail saved before the Worker said; repos that require it.
        public let required: Bool?

        /// As a line in the checks.
        public var check: Check {
            let states = ["approved": "success", "disapproved": "failure"]
            return Check(name: "PolicyBot", state: states[state] ?? "pending", url: url, required: required ?? true)
        }
    }

    /// The checks as the PR shows them: PolicyBot among the rest, since GitHub requires it like any other. Required first,
    /// then what needs looking at, then by name.
    public var listedChecks: [Check] {
        let rank = ["failure": 0, "pending": 1, "success": 2, "skipped": 3]
        return ((policy.map { [$0.check] } ?? []) + checks).sorted { first, second in
            let order = { (check: Check) in (check.required == false ? 1 : 0, rank[check.state] ?? 3) }
            return order(first) != order(second)
                ? order(first) < order(second)
                : first.name.localizedCaseInsensitiveCompare(second.name) == .orderedAscending
        }
    }

    private var knowsRequired: Bool {
        checks.contains { $0.required != nil }
    }

    /// The checks that decide anything: the required ones. A detail saved before the Worker said has only all.
    public var decidingChecks: [Check] {
        knowsRequired || checks.isEmpty ? listedChecks.filter { $0.required != false } : listedChecks
    }

    /// "1/3 required checks pass".
    public var checksSummary: String {
        let total = decidingChecks.count
        guard total > 0 else {
            return "No required checks"
        }
        let passing = decidingChecks.filter { $0.state == "success" }.count
        return "\(passing)/\(total) \(knowsRequired || checks.isEmpty ? "required checks" : "checks") pass"
    }

    public struct Reviewer: Decodable, Identifiable, Equatable, Sendable {
        public let login: String
        public let avatarUrl: String?
        public let state: String
        /// Present when this pending reviewer is a GitHub team: its slug for `reviewer_remove`.
        public let teamSlug: String?

        public init(login: String, avatarUrl: String?, state: String, teamSlug: String? = nil) {
            self.login = login
            self.avatarUrl = avatarUrl
            self.state = state
            self.teamSlug = teamSlug
        }

        public var isTeam: Bool {
            teamSlug != nil
        }

        public var isPending: Bool {
            state == "REQUESTED"
        }

        /// The identifier sent to GitHub's `requested_reviewers` API (team slug for a team, login for a user).
        public var requestTarget: String {
            teamSlug ?? login
        }

        public var id: String {
            teamSlug.map { "team:\($0.lowercased())" } ?? login.lowercased()
        }
    }

    /// Absent only in a sample detail. GitHub's own id, which marking a file viewed needs.
    public let id: String?
    public let url: String
    /// GitHub's state. Absent in a detail stored before it was read; stored ones are PRs on Jai's lists, which are open.
    public let state: String?
    public let head: String
    public let base: String
    public let headBranch: String
    /// When it was opened, as a draft or not. Absent in a detail stored before the Worker read it.
    public let createdAt: Date?
    public let author: Author?
    public let isAuthor: Bool
    /// These three are absent in a detail stored before the Worker read them. A GitHub App, a `[bot]` login, or an
    /// account the Worker's `BOT_AUTHORS` names.
    public let authorIsBot: Bool?
    public let requestedBy: RequestedBy?
    /// The Linear issues the title and branch name, as Linear has them where the Worker can ask.
    public let tickets: [PRListTicket]?
    public let body: String
    public let additions: Int
    public let deletions: Int
    public let changedFiles: Int
    public let reviewDecision: String?
    public let mergeState: String
    let mergeDetails: MergeDetails?
    let changeRequesters: [String]?
    let hasUnverifiedCommits: Bool?
    /// These four are absent in a detail stored before they were read.
    public let mergeMethod: String?
    public let policy: Policy?
    public let reviewers: [Reviewer]?
    public let viewedFiles: [String]?
    public let labels: [Label]
    public let checks: [Check]
    public let comments: Nodes<Comment>
    public let reviews: Nodes<Review>
    public let reviewThreads: Nodes<Thread>
    /// Present only on a live read: the Worker's rows carry the title otherwise.
    public let title: String?
    /// The person's unsubmitted review on GitHub, from a Worker that reads it (`PRPendingReviewAnswer`).
    public let pendingReview: PRPendingReviewAnswer

    public var listState: PrListState {
        PrListState(rawValue: (state ?? "open").capitalized) ?? .open
    }

    /// "opened 3 days ago", in the words a comment's date is in. Nil where the Worker has not said when.
    public func opened(
        now: Date = .now,
        locale: Locale = .autoupdatingCurrent,
        calendar: Calendar = .autoupdatingCurrent
    ) -> String? {
        createdAt.map { opened in
            let style = Date.AnchoredRelativeFormatStyle(
                anchor: opened,
                presentation: .numeric,
                unitsStyle: .abbreviated,
                locale: locale,
                calendar: calendar
            )
            return "opened \(style.format(now))"
        }
    }

    /// "23 November 2026 at 14:02", for VoiceOver: the whole date.
    public var openedInFull: String? {
        openedInFull()
    }

    public func openedInFull(
        locale: Locale = .autoupdatingCurrent,
        calendar: Calendar = .autoupdatingCurrent,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> String? {
        createdAt.map {
            $0.formatted(
                Date.FormatStyle(
                    date: .long, time: .shortened, locale: locale, calendar: calendar, timeZone: timeZone
                )
            )
        }
    }

    public static func decode(_ data: Data) throws -> PullRequestDetail {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(PullRequestDetail.self, from: data)
    }

    /// One thing said on the PR, in the order it was said. A review that says nothing but carries inline comments has
    /// no entry of its own: its comments are in their threads.
    public enum Entry: Identifiable, Sendable {
        case comment(Comment)
        case review(Review)
        case thread(Thread)

        public var id: String {
            switch self {
            case let .comment(comment): comment.id
            case let .review(review): review.id
            case let .thread(thread): thread.id
            }
        }

        fileprivate var date: Date {
            switch self {
            case let .comment(comment): comment.createdAt
            case let .review(review): review.submittedAt ?? .distantPast
            case let .thread(thread): thread.comments.nodes.first?.createdAt ?? .distantPast
            }
        }
    }

    /// Newest first is GitHub's own order; the toggle over the conversation flips it (Jai's feedback, build 305).
    public func conversation(newestFirst: Bool) -> [Entry] {
        let spoken = comments.nodes.map(Entry.comment)
        let reviewed = reviews.nodes.filter { !($0.state == "COMMENTED" && $0.body.isEmpty) }.map(Entry.review)
        let oldestFirst = (spoken + reviewed + reviewThreads.nodes.map(Entry.thread)).sorted { $0.date < $1.date }
        return newestFirst ? oldestFirst.reversed() : oldestFirst
    }

    /// The conversation's entry that holds the comment a link names (jai/prhub#218): a line comment's thread, a
    /// comment, or a review that has an entry of its own. Nil when the detail has no such comment here, or was stored
    /// before it carried GitHub's numbers for them: the link then opens on GitHub.
    public func entryID(for anchor: PRCommentAnchor) -> String? {
        switch anchor {
        case let .reviewComment(number):
            reviewThreads.nodes.first { $0.comments.nodes.contains { $0.databaseId == number } }?.id
        case let .issueComment(number):
            comments.nodes.first { $0.databaseId == number }?.id
        case let .review(number):
            conversation(newestFirst: false).first {
                if case let .review(review) = $0 {
                    review.databaseId == number
                } else {
                    false
                }
            }?.id
        }
    }

    /// IDs of every review, issue comment, and thread comment currently present on the PR, used to ignore pre-existing
    /// entries when reconciling an interrupted review submission.
    var reviewEntryIDs: Set<String> {
        var ids = Set(reviews.nodes.map(\.id))
        ids.formUnion(comments.nodes.map(\.id))
        for thread in reviewThreads.nodes {
            ids.formUnion(thread.comments.nodes.map(\.id))
        }
        return ids
    }
}

/// What a detail says of the person's pending review on GitHub. Its key is always there from a Worker that reads
/// pending reviews, null when the person has none, and absent from an older Worker: with that one the app keeps line
/// comments on the device and sends them with the review, as it always did.
public enum PRPendingReviewAnswer: Decodable, Hashable, Sendable {
    /// No `pendingReview` key: the Worker does not know pending reviews.
    case unsupported
    /// The Worker knows them, and the person has none on this PR.
    case none
    case review(PRPendingReview)

    /// Whether the PR's review lives on GitHub: every pending comment is sent there as it is written.
    public var isSupported: Bool {
        self != .unsupported
    }

    /// GitHub's pending comments; none without a pending review.
    public var comments: [PRPendingReview.Comment] {
        guard case let .review(review) = self else {
            return []
        }
        return review.comments
    }
}

extension KeyedDecodingContainer {
    /// The synthesized decoding of `PullRequestDetail` reads its `pendingReview` through this, so an absent key is an
    /// answer of its own and not a failure. A pending review this app can't read at all counts as none.
    func decode(_: PRPendingReviewAnswer.Type, forKey key: Key) throws -> PRPendingReviewAnswer {
        guard contains(key) else {
            return .unsupported
        }
        return (try? decode(PRPendingReview.self, forKey: key)).map(PRPendingReviewAnswer.review) ?? .none
    }
}

/// GitHub's Markdown is full of what only a web page draws: HTML comments from PR templates, badges and bots' tags.
public enum PRMarkdown {
    /// The words of the task at `index`, counted as the pr-viewer Worker counts them (`toggleTask`): none inside an HTML
    /// comment or a code fence.
    public static func taskText(in body: String, at index: Int) -> String? {
        let task = /^(\s*[-*] \[)[ xX](\] )/
        var seen = 0
        var inFence = false
        var inComment = false
        for line in body.components(separatedBy: "\n") {
            if inComment {
                inComment = !line.contains("-->")
            } else if let open = line.range(of: "<!--") {
                inComment = !line[open.lowerBound...].contains("-->")
            } else if line.wholeMatch(of: /\s*```.*/) != nil {
                inFence.toggle()
            } else if !inFence, let match = line.prefixMatch(of: task) {
                if seen == index {
                    return String(line[match.range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                seen += 1
            }
        }
        return nil
    }

    /// HTML GitHub draws that Markdown has no word for: dropped, keeping what is between. `<details>` and `<summary>`
    /// stay for `MarkdownBlocks`, which folds them; `<img>` becomes a Markdown image first.
    private static let webOnlyTags = """
    br|sub|sup|p|div|img|picture|source|a|b|i|em|strong|span|kbd|hr|ul|ol|li|h[1-6]|\
    table|tr|td|th|tbody|thead|relative-time
    """

    /// GitHub's Markdown as `MarkdownText` reads it: no HTML comments, a badge's image dropped for its link, `<img>` as
    /// a Markdown image, other web-only tags gone, and tasks as ☐ and ☑︎.
    /// A cleaned description that opens on an ATX heading (`## Checklist`): the heading's words and the text after it, so
    /// the heading can share its row with the description's buttons (Jai's feedback, build 305). `nil` when the text
    /// opens on anything else. The rest keeps every task, so a checkbox's index is the same in it as in the whole.
    public static func leadingHeading(_ text: String) -> (heading: String, rest: String)? {
        // GitHub's bodies end lines in "\r\n", which Swift counts as one Character, not a "\n".
        let lines = text.split(maxSplits: 1, omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard let first = lines.first, let match = first.wholeMatch(of: /#{1,6}[ \t]+(.+?)[ \t#]*/) else {
            return nil
        }
        let rest = lines.count > 1 ? lines[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        return (String(match.1), rest)
    }

    public static func clean(_ source: String) -> String {
        var text = source.replacing(/(?i)<img\b[^>]*>/) { tag in
            let attributes = String(tag.output)
            guard let src = attributes.firstMatch(of: /(?i)\bsrc="([^"]+)"/)?.1 else {
                return ""
            }
            let alt = attributes.firstMatch(of: /(?i)\balt="([^"]*)"/)?.1 ?? ""
            return "\n\n![\(alt)](\(src))\n\n"
        }
        let rules: [(String, String)] = [
            (#"(?s)<!--.*?-->"#, ""),
            (#"\[!\[([^\]]*)\]\([^)]*\)\]\(([^)]*)\)"#, "[$1]($2)"),
            ("(?i)</?(\(webOnlyTags))\\b[^>]*>", ""),
            (#"(?m)^(\s*[-*]) \[[xX]\] "#, "$1 ☑︎ "),
            (#"(?m)^(\s*[-*]) \[ \] "#, "$1 ☐ "),
        ]
        for (pattern, replacement) in rules {
            text = text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public extension PullRequestDetail {
    /// Who the PR is from, in a person's words: the human a bot opened it for and the bot, a bot alone, or the author.
    /// A bot always says it is one, after the agent Linear delegated the ticket to where there is one. VoiceOver's words.
    var byline: String {
        let author = author.map { $0.name ?? $0.login } ?? "ghost"
        guard authorIsBot == true else {
            return author
        }
        let bot = [agent?.login, "\(self.author?.login ?? author) (bot)"].compactMap(\.self).joined(separator: ", ")
        guard let human = requestedBy.flatMap({ $0.name ?? $0.login }) else {
            return bot
        }
        return "\(human) via \(bot)"
    }

    /// The first name of the human a bot opened the PR for, or their login where only that is known.
    var requesterShortName: String? {
        guard authorIsBot == true, let requestedBy else {
            return nil
        }
        return requestedBy.name?.split(separator: " ").first.map(String.init) ?? requestedBy.login
    }

    /// The agent Linear delegated the PR's ticket to, with its name and picture in Linear, on a PR a bot opened. The
    /// ticket is the one that named the human, where Linear named them.
    var agent: Author? {
        guard authorIsBot == true else {
            return nil
        }
        let delegated = (tickets ?? []).first { ticket in
            ticket.found == true && ticket.delegate != nil
                && (requestedBy?.source != "linear" || ticket.assignee == requestedBy?.name)
        }
        return delegated.flatMap { ticket in
            ticket.delegate.map { Author(login: $0, avatarUrl: ticket.delegateAvatar, name: $0) }
        }
    }

    /// The face beside the byline: the human a bot opened it for, else the author.
    var bylineAvatar: Author? {
        guard authorIsBot == true, let human = requestedBy, let login = human.login ?? human.name else {
            return author
        }
        return Author(login: login, avatarUrl: human.avatarUrl, name: human.name)
    }

    /// The title without the brackets naming tickets the page shows: `[ENG-1686] [CORE-12] Count it once` is "Count it
    /// once" over ENG-1686 and CORE-12. A bracket naming anything else stays.
    func title(_ title: String) -> String {
        let shown = Set((tickets ?? []).map { $0.key.uppercased() })
        guard !shown.isEmpty else {
            return title
        }
        let kept = title.replacing(/\s*\[([^\]]*)\]/) { bracket in
            let keys = bracket.output.1.split(separator: ",").map {
                $0.trimmingCharacters(in: .whitespaces).uppercased()
            }
            return keys.allSatisfy(shown.contains) ? "" : String(bracket.output.0)
        }
        let trimmed = kept.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? title : trimmed
    }

    /// Whether GitHub and PolicyBot both allow merging this PR now.
    var isReadyToMerge: Bool {
        state != "merged" && state != "closed"
            && ["CLEAN", "HAS_HOOKS"].contains(mergeState)
            && (policy?.state ?? "approved") == "approved"
    }

    /// The button label matching this repo's configured merge method.
    var mergeActionTitle: String {
        switch mergeMethod {
        case "SQUASH": "Squash and merge"
        case "REBASE": "Rebase and merge"
        default: "Merge"
        }
    }
}
