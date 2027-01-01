import DurableNetworking
import Foundation
@testable import PRKit
import PRKitTestSupport
import SwiftUI
import Testing

/// jai/prhub#218: a link in a PR's words opens. One of the PR's own comments shows on its page, another PR opens in
/// PRHub, and anything else goes to the system. Before, every PR link was pushed under the Ask sheet and the tap did
/// nothing anyone could see.
@MainActor
struct PRIssue218LinkTests {
    @MainActor
    final class Host: PRKitHost {
        let access = PRViewerAccess.offline
        var configuration = PRKitConfiguration.everything
        var outbox: (any PRKitOutbox)? {
            nil
        }

        let apnsEnvironment = "sandbox"
        let samples: PRSampleSet? = nil
        let launchOptions = PRKitLaunchOptions.none
        let transport: any HTTPTransport = UnexpectedTransport()
        func log(_: String) {}
        func receive(_: PRKitEvent) {}
    }

    /// The links `onward` was handed: the stack's handler, or the system's.
    @MainActor
    final class Onward {
        private(set) var urls: [URL] = []

        var action: OpenURLAction {
            OpenURLAction { [self] url in
                urls.append(url)
                return .handled
            }
        }
    }

    private let ref = PullRequestRef(repo: "acme/web", number: 412)

    private func url(_ text: String) -> URL {
        URL(string: text)!
    }

    // MARK: The link

    @Test func issue218AGitHubFragmentNamesTheCommentItLinksTo() {
        #expect(PRCommentAnchor(fragment: "discussion_r5001") == .reviewComment(5001))
        #expect(PRCommentAnchor(fragment: "r5001") == .reviewComment(5001), "the files page's name for it")
        #expect(PRCommentAnchor(fragment: "issuecomment-42") == .issueComment(42))
        #expect(PRCommentAnchor(fragment: "pullrequestreview-9") == .review(9))
        for fragment in ["", "diff-abcR12", "discussion_r", "discussion_rx1", "r", "review", "issuecomment-0",
                         "issuecomment--3", "pullrequestreview-1a", "discussion_r１２"]
        {
            #expect(PRCommentAnchor(fragment: fragment) == nil, "\(fragment) names no comment")
        }
        for anchor in [PRCommentAnchor.reviewComment(5), .issueComment(6), .review(7)] {
            #expect(PRCommentAnchor(fragment: anchor.fragment) == anchor, "its own fragment names it back")
        }
    }

    @Test func issue218APRLinkCarriesTheCommentItsFragmentNames() {
        let page = PRLink(url: url("https://github.com/acme/web/pull/412#discussion_r5001"))
        #expect(page == PRLink(ref: ref, showsDiff: false, comment: .reviewComment(5001)))
        let files = PRLink(url: url("https://github.com/acme/web/pull/412/files#r5001"))
        #expect(files == PRLink(ref: ref, showsDiff: false, comment: .reviewComment(5001)), "a comment is on the page")
        let diffLine = PRLink(url: url("https://github.com/acme/web/pull/412/files#diff-abcR12"))
        #expect(diffLine == PRLink(ref: ref, showsDiff: true), "a line of the diff is still the diff")
    }

    @Test func issue218ALinkGoesToThisPRsCommentAnotherPROrElsewhere() {
        #expect(PRLinkTarget(url("https://github.com/acme/web/pull/412#discussion_r5001"), from: ref)
            == .comment(.reviewComment(5001)))
        #expect(PRLinkTarget(url("https://github.com/ACME/Web/pull/412#issuecomment-42"), from: ref)
            == .comment(.issueComment(42)), "GitHub's names ignore case")
        #expect(PRLinkTarget(url("https://github.com/acme/web/pull/412"), from: ref) == .thisPullRequest(showsDiff: false))
        #expect(PRLinkTarget(url("https://github.com/acme/web/pull/412/files"), from: ref)
            == .thisPullRequest(showsDiff: true))
        #expect(PRLinkTarget(url("https://github.com/acme/mobile/pull/57#pullrequestreview-9"), from: ref)
            == .pullRequest(PRLink(ref: PullRequestRef(repo: "acme/mobile", number: 57), comment: .review(9))))
        #expect(PRLinkTarget(url("https://github.com/acme/web/pull/413"), from: ref)
            == .pullRequest(PRLink(ref: PullRequestRef(repo: "acme/web", number: 413))))
        for other in ["https://github.com/acme/web/issues/9", "https://example.com/docs#discussion_r1",
                      "https://github.com/acme/web/blob/main/README.md"]
        {
            #expect(PRLinkTarget(url(other), from: ref) == .elsewhere, "\(other) is not a PR")
        }
    }

    // MARK: The comment on the page

    private func detail(databaseIds: Bool) throws -> PullRequestDetail {
        let number = { (id: Int) in databaseIds ? #""databaseId":\#(id),"# : "" }
        return try PullRequestDetail.decode(Data("""
        {"url":"https://github.com/acme/web/pull/412","head":"h","base":"main","headBranch":"b","author":null,
        "isAuthor":false,"body":"","additions":0,"deletions":0,"changedFiles":0,"reviewDecision":null,
        "mergeState":"CLEAN","labels":[],"checks":[],
        "comments":{"nodes":[{"id":"IC_1",\(number(42))"author":null,"body":"Hi","createdAt":"2026-11-06T04:00:00Z"}]},
        "reviews":{"nodes":[
          {"id":"PRR_1",\(number(9))"author":null,"state":"APPROVED","body":"Yes","submittedAt":"2026-11-06T05:00:00Z"},
          {"id":"PRR_2",\(number(10))"author":null,"state":"COMMENTED","body":"","submittedAt":"2026-11-06T05:00:00Z"}]},
        "reviewThreads":{"nodes":[{"id":"PRRT_1","isResolved":true,"path":"a.ts","line":3,"diffSide":"RIGHT",
          "comments":{"nodes":[
            {"id":"PRRC_1",\(number(5001))"author":null,"body":"Why?","createdAt":"2026-11-06T04:00:00Z"},
            {"id":"PRRC_2",\(number(5002))"author":null,"body":"Because","createdAt":"2026-11-06T04:10:00Z"}]}}]},
        "title":null}
        """.utf8))
    }

    @Test func issue218ALinkedCommentIsFoundInItsConversationEntry() throws {
        let detail = try detail(databaseIds: true)
        #expect(detail.entryID(for: .reviewComment(5002)) == "PRRT_1", "a line comment, a reply included, is its thread")
        #expect(detail.entryID(for: .issueComment(42)) == "IC_1")
        #expect(detail.entryID(for: .review(9)) == "PRR_1")
        #expect(detail.entryID(for: .review(10)) == nil, "a review with no words has no entry of its own")
        #expect(detail.entryID(for: .reviewComment(1)) == nil, "not among the comments read")
    }

    @Test func issue218ADetailStoredBeforeGitHubsNumbersFindsNoComment() throws {
        let detail = try detail(databaseIds: false)
        #expect(detail.comments.nodes[0].databaseId == nil)
        #expect(detail.entryID(for: .issueComment(42)) == nil, "the link then opens on GitHub")
    }

    // MARK: Following it

    /// Kept for the test's length: a session's model is the kit's.
    private let kit = PRKitController(host: Host(), storage: .inMemory(), network: PRNetwork(isOnline: true))

    private func session() -> PRSession {
        kit.model.session(for: ref)
    }

    @Test func issue218AskLinkToThisPRsCommentClosesTheSheetOntoIt() {
        let session = session()
        let onward = Onward()
        session.isShowingAsk = true
        session.follow(
            url("https://github.com/acme/web/pull/412#discussion_r5001"), from: .ask, opener: nil, onward: onward.action
        )
        #expect(!session.isShowingAsk, "the sheet closes")
        #expect(session.linkedComment?.anchor == .reviewComment(5001), "the page is asked to show the comment")
        #expect(onward.urls.isEmpty, "nothing is pushed, and GitHub isn't opened")
    }

    @Test func issue218AskLinkToAnotherPRClosesTheSheetAndOpensIt() {
        let session = session()
        let onward = Onward()
        session.isShowingAsk = true
        let other = url("https://github.com/acme/mobile/pull/57#issuecomment-3")
        session.follow(other, from: .ask, opener: nil, onward: onward.action)
        #expect(!session.isShowingAsk, "the sheet closes, so the PR opened is in sight")
        #expect(onward.urls == [other], "the stack opens it")
        #expect(session.linkedComment == nil)
    }

    @Test func issue218AskLinkElsewhereGoesToTheSystemAndKeepsTheSheet() {
        let session = session()
        let onward = Onward()
        session.isShowingAsk = true
        let issue = url("https://github.com/acme/web/issues/9")
        session.follow(issue, from: .ask, opener: nil, onward: onward.action)
        #expect(onward.urls == [issue])
        #expect(session.isShowingAsk, "the browser comes up over the app; the chat is still there after")
    }

    @Test func issue218PageLinkToThisPRPushesNothing() {
        let session = session()
        let onward = Onward()
        session.follow(url("https://github.com/acme/web/pull/412"), from: .page, opener: nil, onward: onward.action)
        session.follow(
            url("https://github.com/acme/web/pull/412#issuecomment-42"), from: .page, opener: nil, onward: onward.action
        )
        #expect(onward.urls.isEmpty, "the PR isn't pushed over itself")
        #expect(session.linkedComment?.anchor == .issueComment(42))
    }

    @Test func issue218TheSameLinkTwiceAsksAgain() {
        #expect(PRLinkedComment(.issueComment(42)) != PRLinkedComment(.issueComment(42)))
    }
}
