import Foundation

/// A PR named by a link: it may be on neither of the lists.
public struct PullRequestRef: Hashable, Codable, Sendable {
    public let repo: String
    public let number: Int

    public init(repo: String, number: Int) {
        self.repo = repo
        self.number = number
    }

    /// `https://github.com/{owner}/{repo}/pull/{number}`, with anything after the number.
    public init?(url: URL) {
        let parts = url.pathComponents.filter { $0 != "/" }
        guard url.host()?.lowercased() == "github.com", parts.count >= 4, parts[2] == "pull", let number = Int(parts[3]) else {
            return nil
        }
        repo = "\(parts[0])/\(parts[1])"
        self.number = number
    }
}

/// A comment on a PR, as a GitHub link's fragment names it, by GitHub's number for it (its `databaseId`).
public enum PRCommentAnchor: Hashable, Sendable {
    /// A comment on a line: `#discussion_r123` on the PR's page, `#r123` on its files.
    case reviewComment(Int)
    /// A comment on the PR itself: `#issuecomment-123`.
    case issueComment(Int)
    /// A submitted review: `#pullrequestreview-123`.
    case review(Int)

    /// The comment `fragment` names, without its `#`. Nil for anything else, a line of the diff (`#diff-…`) included.
    public init?(fragment: String) {
        let kinds: [(String, (Int) -> Self)] = [
            ("discussion_r", Self.reviewComment), ("issuecomment-", Self.issueComment),
            ("pullrequestreview-", Self.review), ("r", Self.reviewComment),
        ]
        for (prefix, kind) in kinds where fragment.hasPrefix(prefix) {
            let digits = fragment.dropFirst(prefix.count)
            guard !digits.isEmpty, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber), let number = Int(digits),
                  number > 0
            else {
                return nil
            }
            self = kind(number)
            return
        }
        return nil
    }

    /// The fragment GitHub links to it with on the PR's page, without its `#`.
    public var fragment: String {
        switch self {
        case let .reviewComment(number): "discussion_r\(number)"
        case let .issueComment(number): "issuecomment-\(number)"
        case let .review(number): "pullrequestreview-\(number)"
        }
    }
}

/// A PR and what of it a link asks to see: GitHub's `/files` and `/changes` pages are its diff (not one commit's,
/// `/files/<sha>`, which PRHub doesn't show), anything else its page;
/// a fragment that names a comment (`PRCommentAnchor`), that comment on its page.
public struct PRLink: Hashable, Sendable {
    public let ref: PullRequestRef
    public let showsDiff: Bool
    public let comment: PRCommentAnchor?

    public init(ref: PullRequestRef, showsDiff: Bool = false, comment: PRCommentAnchor? = nil) {
        self.ref = ref
        self.showsDiff = showsDiff
        self.comment = comment
    }

    public init?(url: URL) {
        guard let ref = PullRequestRef(url: url) else {
            return nil
        }
        let parts = url.pathComponents.filter { $0 != "/" }
        let comment = url.fragment.flatMap(PRCommentAnchor.init(fragment:))
        // A comment is on the PR's page, wherever GitHub showed it: the page is where PRHub shows it.
        self.init(
            ref: ref, showsDiff: comment == nil && parts.count == 5 && ["files", "changes"].contains(parts[4]),
            comment: comment
        )
    }
}

/// Where a link tapped in a PR's words goes, seen from that PR (jai/prhub#218): one of its comments, the PR itself,
/// another PR, or somewhere that isn't a PR at all.
public enum PRLinkTarget: Equatable, Sendable {
    /// A comment on this PR: its page, scrolled to the comment.
    case comment(PRCommentAnchor)
    /// This PR, its page or its diff as the link says.
    case thisPullRequest(showsDiff: Bool)
    /// A page of this PR that PRHub doesn't show (its commits, a commit or one commit's diff, its checks): GitHub's, in
    /// the browser.
    case gitHubPage
    /// Another PR, in PRHub.
    case pullRequest(PRLink)
    /// Not a PR: the system opens it, GitHub's other pages in the browser.
    case elsewhere

    public init(_ url: URL, from ref: PullRequestRef) {
        guard let link = PRLink(url: url) else {
            self = .elsewhere
            return
        }
        guard link.ref.number == ref.number, link.ref.repo.caseInsensitiveCompare(ref.repo) == .orderedSame else {
            self = .pullRequest(link)
            return
        }
        let parts = url.pathComponents.filter { $0 != "/" }
        if let comment = link.comment {
            self = .comment(comment)
        } else if parts.count == 4 || link.showsDiff {
            self = .thisPullRequest(showsDiff: link.showsDiff)
        } else {
            self = .gitHubPage
        }
    }
}

/// Finds the PR a piece of text names: a github.com PR link, or `owner/repo#N`. The way in for anything that hands
/// PRKit words rather than a tap: a link opened in the app, and later the clipboard, a share sheet or a quick jump.
public enum PRLinkParser {
    /// The PR `text` names, read whole after trimming: a link (`https://github.com/o/r/pull/12`, with anything after
    /// the number) or a ref (`o/r#12`). Nil for anything else, a link to another site included.
    public static func ref(in text: String) -> PullRequestRef? {
        link(in: text)?.ref
    }

    /// The PR `text` names and whether it names its diff: a link to `…/pull/12/files` does, a ref never.
    public static func link(in text: String) -> PRLink? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: text), url.scheme?.lowercased() == "https", let link = PRLink(url: url) {
            return link
        }
        return shortRef(text).map { PRLink(ref: $0) }
    }

    /// `owner/repo#N`: GitHub's own names, letters, digits, `-`, `_` and `.`, and a number above zero.
    private static func shortRef(_ text: String) -> PullRequestRef? {
        let parts = text.split(separator: "#", omittingEmptySubsequences: false)
        guard parts.count == 2, let number = Int(parts[1]), number > 0 else {
            return nil
        }
        let names = parts[0].split(separator: "/", omittingEmptySubsequences: false)
        let isName = { (name: Substring) in
            !name.isEmpty && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
        }
        guard names.count == 2, names.allSatisfy(isName) else {
            return nil
        }
        return PullRequestRef(repo: "\(names[0])/\(names[1])", number: number)
    }
}
