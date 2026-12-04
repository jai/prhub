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
    private func detailWithReviewers() throws -> PullRequestDetail {
        let json = """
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
        return try PullRequestDetail.decode(Data(json.utf8))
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

        let panelView = PRReviewersPanel(session: session, detail: detail)
        let panelWindow = try DrawnWindow(panelView, size: CGSize(width: 340, height: 460), in: scheme)
        defer { panelWindow.close() }
        let panelBitmap = try await panelWindow.picture(named: "reviewers-panel-\(scheme)")
        #expect(panelBitmap.width > 0 && panelBitmap.height > 0)
    }
}
