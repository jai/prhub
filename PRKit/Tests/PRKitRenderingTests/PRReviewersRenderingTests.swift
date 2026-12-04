import Foundation
@testable import PRKit
import PRKitCore
import PRKitDesign
import SwiftUI
import Testing

/// Reviews card (submitted rows + pending rows with remove buttons + Add reviewer button) and the Add reviewer picker
/// rendered in light and dark mode on both iOS and macOS.
@MainActor
struct PRReviewersRenderingTests {
    private static let sampleDetailJSON = """
    {"id":"PR_1","url":"https://github.com/acme/web/pull/412","state":"open","head":"sample-412",
     "base":"main","headBranch":"mona/retry","author":{"login":"mona","avatarUrl":null},"isAuthor":false,
     "body":"","additions":14,"deletions":2,"changedFiles":2,"reviewDecision":"APPROVED",
     "mergeState":"CLEAN","mergeMethod":"SQUASH",
     "reviewers":[
       {"login":"ada-l","avatarUrl":null,"state":"COMMENTED"},
       {"login":"alice","avatarUrl":null,"state":"APPROVED"},
       {"login":"grace-h","avatarUrl":null,"state":"REQUESTED"},
       {"login":"Core Team","avatarUrl":null,"state":"REQUESTED","teamSlug":"core-team"}
     ],
     "viewedFiles":[],"labels":[],"checks":[
       {"name":"test","state":"success","url":null,"required":true,"workflow":"CI"}
     ],
     "comments":{"nodes":[]},"reviews":{"nodes":[]},"reviewThreads":{"nodes":[]},
     "pendingReview":null,"title":"Show a retry button when checkout fails"}
    """

    private func detailWithReviewers() throws -> PullRequestDetail {
        try PullRequestDetail.decode(Data(Self.sampleDetailJSON.utf8))
    }

    private func session(for detail: PullRequestDetail) async -> PRSession {
        var samples = PRSampleSet(samples: [], mergedReviewed: [], mergedMine: [], answersOnPhone: true)
        samples.repoReviewers = PRRepoReviewers(reviewers: PRSampleSet.sampleReviewers, canEdit: true)
        let model = PRsModel(
            client: PRViewerClient(access: .offline, exchange: { _ in throw URLError(.notConnectedToInternet) }),
            samples: samples, storage: .inMemory(), network: PRNetwork(isOnline: true)
        )
        let session = PRSession(
            ref: PullRequestRef(repo: "acme/web", number: 412), title: detail.title,
            content: PRContent(detail: detail, document: nil), tappedAt: 0, model: model
        )
        await session.loadReviewers()
        return session
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func reviewsCardAndPickerRenderCleanly(_ scheme: ColorScheme) async throws {
        let detail = try detailWithReviewers()
        let session = await session(for: detail)
        let folds = FoldSet()
        folds.toggle("reviewers")

        let cardView = PRStatusCard(session: session, detail: detail, folds: folds)
            .padding(Space.lg)
            .background(Color.groundPage)
        let cardWindow = try DrawnWindow(cardView, size: CGSize(width: 390, height: 340), in: scheme)
        defer { cardWindow.close() }
        let cardBitmap = try await cardWindow.picture(named: "reviewers-card-\(scheme)")
        #expect(cardBitmap.width > 0 && cardBitmap.height > 0)

        let panelView = PRReviewersPanel(session: session)
        let panelWindow = try DrawnWindow(panelView, size: CGSize(width: 340, height: 460), in: scheme)
        defer { panelWindow.close() }
        let panelBitmap = try await panelWindow.picture(named: "reviewers-panel-\(scheme)")
        #expect(panelBitmap.width > 0 && panelBitmap.height > 0)
    }

    @Test func statusCardTracksLiveDetailWhenSessionUpdates() async throws {
        let initial = try detailWithReviewers()
        let session = await session(for: initial)
        let folds = FoldSet()
        folds.toggle("reviewers")

        let cardView = PRStatusCard(session: session, detail: initial, folds: folds)
            .padding(Space.lg)
            .background(Color.groundPage)
        let cardWindow = try DrawnWindow(cardView, size: CGSize(width: 390, height: 400), in: .light)
        defer { cardWindow.close() }
        let before = try await cardWindow.picture(named: "reviewers-card-live-before")

        // Simulate a completed reviewer write updating `session.state` without rebuilding the parent view's `detail`.
        let updatedData = PRSampleSet.applying(
            .reviewerAdd(reviewer: "bob", team: false),
            to: Data(Self.sampleDetailJSON.utf8),
            login: "you",
            reviewers: PRSampleSet.sampleReviewers
        )
        let updated = try PullRequestDetail.decode(updatedData)
        #expect(updated.reviewers?.contains { $0.login == "bob" } == true)
        session.rebuildRows(detail: updated)
        #expect(session.content?.detail.reviewers?.contains { $0.login == "bob" } == true)
        try await Task.sleep(for: .milliseconds(400))

        let after = try await cardWindow.picture(named: "reviewers-card-live-after")
        let changed = zip(before.bytes, after.bytes).contains { $0 != $1 }
        #expect(changed)
    }
}
