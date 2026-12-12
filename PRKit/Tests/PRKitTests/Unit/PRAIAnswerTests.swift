import Foundation
@testable import PRKit
import PRKitCore
import Testing

/// Reading an AI answer is read again through a failure that passes, and shown at once for one that won't.
struct PRAIAnswerTests {
    @Test(arguments: [URLError.Code.timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost])
    func aNetworkFailurePasses(_ code: URLError.Code) {
        #expect(URLError(code).isPassingAIFailure)
    }

    @Test func theWorkerBusyOrDownPasses() {
        #expect(PRWorkerError.unavailable.isPassingAIFailure)
        #expect(PRWorkerError.limited.isPassingAIFailure)
    }

    @Test func aRefusalOrSignOutIsShown() {
        #expect(!PRWorkerError.refused("The model declined this PR.").isPassingAIFailure)
        #expect(!PRWorkerError.signedOut.isPassingAIFailure)
        #expect(!URLError(.badURL).isPassingAIFailure)
    }

    @Test func aMovedAnswerSaysSo() throws {
        let failure = try JSONDecoder().decode(PRAIFailure.self, from: Data(#"{"error":"moved on","moved":true}"#.utf8))
        #expect(failure.moved == true)
        let plain = try JSONDecoder().decode(PRAIFailure.self, from: Data(#"{"error":"boom"}"#.utf8))
        #expect(plain.moved == nil)
    }

    @Test func theReviewCardShowsEachGeneratingSectionBeforeThereIsAnAnswer() throws {
        #expect(PRReviewCardDetails(
            job: .idle, hasTicket: false, hasScope: false, hasSummary: false, keyLineCount: nil
        ) == nil)
        let card = try #require(PRReviewCardDetails(
            job: .generating, hasTicket: false, hasScope: false, hasSummary: false, keyLineCount: nil
        ))
        #expect(card.scope == .generating)
        #expect(card.summary == .generating)
        #expect(card.keyLines == .generating)
    }

    @Test func aFailedJobKeepsFinishedSectionsIncludingAnEmptyKeyLinesResult() throws {
        let card = try #require(PRReviewCardDetails(
            job: .failed("Review generation timed out."), hasTicket: true, hasScope: false, hasSummary: true,
            keyLineCount: 0
        ))
        #expect(card.scope == .failed)
        #expect(card.summary == .ready)
        #expect(card.keyLines == .ready)
        #expect(card.keyLineCount == 0)
        #expect(card.notice == "Review generation timed out.")
    }

    @Test(arguments: [PRReviewJobStatus.generating, .failed("Review generation failed.")])
    func aTicketlessSummaryHasNoUnfinishedScopeRow(_ job: PRReviewJobStatus) throws {
        let card = try #require(PRReviewCardDetails(
            job: job, hasTicket: false, hasScope: false, hasSummary: true, keyLineCount: nil
        ))
        #expect(card.scope == .hidden)
        #expect(card.summary == .ready)
        #expect(card.keyLines != .hidden)
    }

    @Test(arguments: [
        PRReviewJobStatus.idle, .generating, .failed("Failed."), .moved, .takingLonger,
        .ready(PRKeyLines(items: [], summary: nil, context: PRKeyLines.defaultContext, leftOut: [])),
    ])
    func aCardWithAvailableAIHasNoSettingsLink(_ job: PRReviewJobStatus) throws {
        let url = try #require(URL(string: "prhub://settings/ai"))
        let card = try #require(PRReviewCardDetails(
            job: job, hasTicket: false, hasScope: false, hasSummary: true, keyLineCount: nil, aiSettingsURL: url
        ))
        #expect(card.aiSettingsURL == nil)
    }

    @Test func aCardThatNeedsAKeyShowsTheWorkerPromptAndSettingsLink() throws {
        let url = try #require(URL(string: "prhub://settings/ai"))
        let card = try #require(PRReviewCardDetails(
            job: .notConfigured, hasTicket: false, hasScope: false, hasSummary: false,
            keyLineCount: nil, aiSettingsURL: url
        ))
        #expect(card.aiSettingsURL == url)
        #expect(card.notice == "Add your Anthropic API key in Settings > AI.")
    }
}
