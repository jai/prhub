import Foundation
@testable import PRHubCore
@testable import PRKit
import Testing

/// jai/prhub#218 across the app and PRKit: the links PRHub's fixture puts in an Ask answer and a description are the
/// kind the agent writes, and each goes where the UI tests expect; a GitHub link to a comment, handed to PRHub from
/// another app, opens the PR on that comment.
@MainActor
struct PRHubIssue218LinkTests {
    private let checkout = PullRequestRef(repo: "acme/web", number: 412)

    private func checkoutDetail() throws -> PullRequestDetail {
        let samples = PRHubFixtureEnvironment.issue218LinkSamples(from: .prHub)
        let sample = try #require(samples.samples.first { $0.row.repo == checkout.repo && $0.row.number == checkout.number })
        return try PullRequestDetail.decode(Data(sample.detail.utf8))
    }

    @Test func issue218FixtureCommentsCarryTheNumbersTheirLinksName() throws {
        let detail = try checkoutDetail()
        let thread = try #require(detail.reviewThreads.nodes.first)
        #expect(thread.isResolved, "folded until a link opens it")
        #expect(detail.entryID(for: .reviewComment(5001)) == thread.id)
        #expect(detail.entryID(for: .issueComment(4201)) == detail.comments.nodes.first?.id)
        let link = try #require(detail.body.firstMatch(of: /\((https:[^)]+)\)/)?.1)
        #expect(try PRLinkTarget(#require(URL(string: String(link))), from: checkout) == .comment(.issueComment(4201)))
    }

    @Test func issue218AskAnswerLinksGoToThisPRsCommentsAndAnotherPR() throws {
        let question = PRAskChat.Message(id: "q1", role: "you", text: "Post the code as inline comments.", anchor: nil)
        let chat = PRHubFixtureEnvironment.issue218AskChat(after: question)
        let answer = try #require(chat.messages.last?.text)
        let targets = answer.matches(of: /https:\/\/\S+/).compactMap { URL(string: String($0.output)) }
            .map { PRLinkTarget($0, from: checkout) }
        #expect(targets == [
            .comment(.reviewComment(5001)), .comment(.issueComment(4201)),
            .pullRequest(PRLink(ref: PullRequestRef(repo: "acme/mobile", number: 57))),
        ])
        let detail = try checkoutDetail()
        for case let .comment(anchor) in targets {
            #expect(detail.entryID(for: anchor) != nil, "\(anchor) is on the fixture's page")
        }
    }

    @Test func issue218ASharedLinkToACommentOpensThePROnIt() throws {
        var parts = URLComponents()
        parts.scheme = "prhub-pr"
        parts.host = "open"
        parts.queryItems = [URLQueryItem(name: "url", value: "https://github.com/acme/web/pull/412#discussion_r5001")]
        let incoming = try #require(parts.url)
        let handoff = try #require(PRHubOpenLink(incoming))
        #expect(handoff.link == PRLink(ref: checkout, comment: .reviewComment(5001)))
        let target = try #require(URL(string: "https://github.com/acme/web/pull/412/files#r5001"))
        let shared = try #require(PRHubOpenLink.handoff(for: target))
        let files = try #require(PRHubOpenLink(shared))
        #expect(files.link == PRLink(ref: checkout, comment: .reviewComment(5001)), "a comment shows on the page")
    }
}
