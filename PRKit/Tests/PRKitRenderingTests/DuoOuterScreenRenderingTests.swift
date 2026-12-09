import DurableNetworking
import Foundation
@testable import PRKit
import PRKitCore
import PRKitDesign
import SwiftUI
import Testing
#if os(iOS)
    import UIKit
#endif
#if SWIFT_PACKAGE
    import PRKitTestSupport
#endif

/// Calibrated real-device iPhone Duo outer-screen rendering checks (`359×523pt` window and `300×523pt` effective
/// horizontal canvas beside the `~60pt` vertical side rail). Verifies zero horizontal overflow across `PRsList`,
/// `PRDescriptionView` + `PRThumbTriageBar`, and `PRSearchView` in Light & Dark, Right- & Left-handed modes, and
/// standard & large Dynamic Type, using 100% synthetic `acme/*` data.
@MainActor
@Suite(.serialized)
struct DuoOuterScreenRenderingTests {
    /// Effective outer-screen safe canvas beside a `~60pt` vertical side rail (`359.3 - 60 ≈ 300pt`, `522.7pt` tall).
    private static let outerCanvasSize = CGSize(width: 300, height: 523)
    /// Full outer-display window dimensions (`1078×1568 @3x = 359.3×522.7pt`).
    private static let outerWindowSize = CGSize(width: 359, height: 523)

    @Test(arguments: [
        (Handedness.right, ColorScheme.light, DynamicTypeSize.large, "duo-outer-pr-detail-right-light"),
        (Handedness.left, ColorScheme.dark, DynamicTypeSize.large, "duo-outer-pr-detail-left-dark"),
        (Handedness.right, ColorScheme.light, DynamicTypeSize.xxLarge, "duo-outer-pr-detail-right-xxlarge-light"),
        (Handedness.left, ColorScheme.dark, DynamicTypeSize.xxLarge, "duo-outer-pr-detail-left-xxlarge-dark"),
    ])
    func prDescriptionAndThumbTriageBarHaveZeroHorizontalOverflowAtOuterCanvas(
        handedness: Handedness,
        scheme: ColorScheme,
        textSize: DynamicTypeSize,
        proofName: String
    ) async throws {
        let suiteName = "DuoOuterScreenRenderingTests.Detail.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        PRQuickLabels.parseList("auto-merge, needs-qa").save(to: defaults)

        let detail = try PRSamplePage.detail(
            opened: .now.addingTimeInterval(-3 * 86400),
            tickets: [PRSamplePage.ticket],
            labels: [
                PullRequestDetail.Label(name: "size/L", color: "e11d48"),
                PullRequestDetail.Label(name: "ai-assisted", color: "0e8a16"),
            ],
            body: "## Summary\nAdds a retry button when payment checkout fails so shoppers can recover cleanly."
        )
        let (session, _) = try await PRSamplePage.session(detail)
        session.labelEditing.load = .ready(PRRepoLabels(labels: PRSampleSet.sampleLabels, canEdit: true))
        let nextRef = PullRequestRef(repo: "acme/api", number: 88)
        let opener = PullRequestOpener(
            model: session.model,
            stack: PRStack(show: { _ in }, back: {}, backFromPullRequest: {}, leaveDiff: {}),
            nextInQueue: { _ in nextRef },
            replaceWithPullRequest: { _ in }
        )

        let view = NavigationStack {
            PRDescriptionView(session: session, detail: detail, showDiff: {}, reviewChanges: {})
                .navigationTitle(session.label)
                .inlineNavigationTitle()
                .scrollIndicators(.hidden)
        }
        .defaultAppStorage(defaults)
        .environment(\.handedness, handedness)
        .environment(\.duoVerticalToolbarEdge, handedness == .right ? .trailing : .leading)
        .environment(\.pullRequestOpener, opener)
        .environment(\.loadsAuthorAvatars, false)
        #if os(iOS)
            .environment(\.horizontalSizeClass, .compact)
        #endif

        let window = try DrawnWindow(view, size: Self.outerCanvasSize, in: scheme, textSize: textSize)
        defer { window.close() }
        let bitmap = try await window.picture(named: proofName)
        #expect(bitmap.width > 0 && bitmap.height > 0)
        verifyNoHorizontalOverflow(in: window, context: proofName)
    }

    @Test func thumbTriageBarRendersOnlyOnCompactOuterDisplayAndStaysAbsentOnWiderLayouts() async throws {
        let detail = try PRSamplePage.detail(
            opened: .now.addingTimeInterval(-3 * 86400),
            tickets: [PRSamplePage.ticket],
            body: "## Summary\nAdds a retry button when payment checkout fails so shoppers can recover cleanly."
        )
        let (session, _) = try await PRSamplePage.session(detail)
        let nextRef = PullRequestRef(repo: "acme/api", number: 88)
        let opener = PullRequestOpener(
            model: session.model,
            stack: PRStack(show: { _ in }, back: {}, backFromPullRequest: {}, leaveDiff: {}),
            nextInQueue: { _ in nextRef },
            replaceWithPullRequest: { _ in }
        )

        let sample = DescriptionRenderSample(session: session, detail: detail, opener: opener)

        #if os(iOS)
            // Compact foldable outer display -> PRThumbTriageBar is anchored at the bottom and mirrors with handedness.
            let outerRight = try await renderPRDescription(
                sample, size: Self.outerCanvasSize, isRegularWidth: false, handedness: .right,
                name: "triage-bar-present-outer-right"
            )
            let outerLeft = try await renderPRDescription(
                sample, size: Self.outerCanvasSize, isRegularWidth: false, handedness: .left,
                name: "triage-bar-present-outer-left"
            )
            #expect(outerRight.extraBottomInset >= 40, "compact outer display anchors PRThumbTriageBar at the bottom")
            #expect(
                bottomBandChangedPixels(outerRight.bitmap, outerLeft.bitmap) > 200,
                "compact outer display triage bar shifts controls across the bottom edge when handedness flips"
            )

            // Standard iPhone, iPad Slide Over, and wide iPad -> PRThumbTriageBar is absent.
            let absentLayouts: [(CGSize, Bool, String)] = [
                (CGSize(width: 393, height: 852), false, "triage-bar-absent-iphone"),
                (CGSize(width: 320, height: 1024), false, "triage-bar-absent-ipad-slideover"),
                (CGSize(width: 1024, height: 768), true, "triage-bar-absent-ipad-wide"),
            ]
            for (size, isRegular, label) in absentLayouts {
                let right = try await renderPRDescription(
                    sample, size: size, isRegularWidth: isRegular, handedness: .right, name: "\(label)-right"
                )
                let left = try await renderPRDescription(
                    sample, size: size, isRegularWidth: isRegular, handedness: .left, name: "\(label)-left"
                )
                #expect(right.extraBottomInset <= 1, "\(label): no bottom PRThumbTriageBar inset (\(right.extraBottomInset))")
                #expect(
                    bottomBandChangedPixels(right.bitmap, left.bitmap) == 0,
                    "\(label): bottom band is unchanged by handedness when PRThumbTriageBar is absent"
                )
            }
        #else
            // macOS wide & narrow windows -> PRThumbTriageBar is always absent.
            for (size, label) in [
                (CGSize(width: 1200, height: 800), "triage-bar-absent-mac-wide"),
                (CGSize(width: 720, height: 480), "triage-bar-absent-mac-narrow"),
            ] {
                let right = try await renderPRDescription(
                    sample, size: size, isRegularWidth: true, handedness: .right, name: "\(label)-right"
                )
                let left = try await renderPRDescription(
                    sample, size: size, isRegularWidth: true, handedness: .left, name: "\(label)-left"
                )
                #expect(right.bitmap.bytes == left.bitmap.bytes, "\(label): no bottom triage bar rendered on macOS")
            }
        #endif
    }

    private struct DescriptionRenderSample {
        let session: PRSession
        let detail: PullRequestDetail
        let opener: PullRequestOpener
    }

    private func renderPRDescription(
        _ sample: DescriptionRenderSample,
        size: CGSize,
        isRegularWidth: Bool,
        handedness: Handedness,
        name: String
    ) async throws -> (bitmap: Bitmap, extraBottomInset: CGFloat) {
        let base = NavigationStack {
            PRDescriptionView(session: sample.session, detail: sample.detail, showDiff: {}, reviewChanges: {})
                .navigationTitle(sample.session.label)
                .inlineNavigationTitle()
                .scrollIndicators(.hidden)
        }
        .environment(\.handedness, handedness)
        .environment(\.pullRequestOpener, sample.opener)
        .environment(\.loadsAuthorAvatars, false)
        #if os(iOS)
            let view = base.environment(\.horizontalSizeClass, isRegularWidth ? .regular : .compact)
        #else
            let view = base
        #endif
        let window = try DrawnWindow(view, size: size, in: .dark)
        defer { window.close() }
        let bitmap = try await window.picture(named: name)
        #if os(iOS)
            let scroll = try #require(
                window.views(UIScrollView.self).max { $0.bounds.height < $1.bounds.height }
            )
            let extraBottom = scroll.adjustedContentInset.bottom - window.window.safeAreaInsets.bottom
            return (bitmap, extraBottom)
        #else
            return (bitmap, 0)
        #endif
    }

    private func bottomBandChangedPixels(_ first: Bitmap, _ second: Bitmap) -> Int {
        guard first.width == second.width, first.height == second.height else {
            return -1
        }
        let bandHeight = min(140, first.height / 4)
        var changed = 0
        for row in (first.height - bandHeight) ..< first.height {
            for col in 0 ..< first.width where first[col, row].distance(to: second[col, row]) >= 24 {
                changed += 1
            }
        }
        return changed
    }

    @Test(arguments: [
        (ColorScheme.light, DynamicTypeSize.large, "duo-outer-prs-list-light"),
        (ColorScheme.dark, DynamicTypeSize.large, "duo-outer-prs-list-dark"),
        (ColorScheme.light, DynamicTypeSize.xxLarge, "duo-outer-prs-list-xxlarge-light"),
    ])
    func prsListRendersCrisplyWithZeroHorizontalOverflowAtOuterCanvas(
        scheme: ColorScheme,
        textSize: DynamicTypeSize,
        proofName: String
    ) async throws {
        let suiteName = "DuoOuterScreenRenderingTests.List.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        PRTicketWarningLabels.parseList("not-ready").save(to: defaults)

        let model = try Self.makeSamplePRsModel()
        await model.refresh(.foreground)
        let navigation = PRNavigation()

        let view = NavigationStack {
            PRsList(model: model, navigation: navigation, selected: nil)
                .scrollIndicators(.hidden)
        }
        .defaultAppStorage(defaults)
        .environment(\.handedness, .right)
        .environment(\.duoVerticalToolbarEdge, .trailing)
        .environment(\.loadsAuthorAvatars, false)

        let window = try DrawnWindow(view, size: Self.outerCanvasSize, in: scheme, textSize: textSize)
        defer { window.close() }
        let bitmap = try await window.picture(named: proofName)
        #expect(bitmap.width > 0 && bitmap.height > 0)
        verifyNoHorizontalOverflow(in: window, context: proofName)
    }

    @Test(arguments: [
        (HandednessEdge.trailing, ColorScheme.light, DynamicTypeSize.large, "duo-outer-search-trailing-rail-light"),
        (HandednessEdge.leading, ColorScheme.dark, DynamicTypeSize.large, "duo-outer-search-leading-rail-dark"),
        (HandednessEdge.trailing, ColorScheme.light, DynamicTypeSize.xxLarge, "duo-outer-search-xxlarge-light"),
    ])
    func searchViewRespectsDuoVerticalToolbarEdgeWithoutHorizontalOverflow(
        railEdge: HandednessEdge,
        scheme: ColorScheme,
        textSize: DynamicTypeSize,
        proofName: String
    ) async throws {
        let searchModel = Self.makeSampleSearchModel()
        await searchModel.loadIfNeeded()

        let view = NavigationStack {
            PRSearchView(model: searchModel) { _ in }
                .inlineNavigationTitle()
        }
        .environment(\.duoVerticalToolbarEdge, railEdge)
        .environment(\.loadsAuthorAvatars, false)

        let window = try DrawnWindow(view, size: Self.outerCanvasSize, in: scheme, textSize: textSize)
        defer { window.close() }
        let bitmap = try await window.picture(named: proofName)
        #expect(bitmap.width > 0 && bitmap.height > 0)
        verifyNoHorizontalOverflow(in: window, context: proofName, ignoreHorizontalScrollers: true)
    }

    @Test func searchViewShiftsRailClearanceBetweenLeadingAndTrailingVerticalRail() async throws {
        let searchModel = Self.makeSampleSearchModel()
        await searchModel.loadIfNeeded()

        func render(edge: HandednessEdge) async throws -> Bitmap {
            let view = NavigationStack {
                PRSearchView(model: searchModel) { _ in }
                    .inlineNavigationTitle()
            }
            .environment(\.duoVerticalToolbarEdge, edge)
            .environment(\.loadsAuthorAvatars, false)
            let window = try DrawnWindow(view, size: Self.outerWindowSize, in: .light)
            defer { window.close() }
            return try await window.picture(named: "duo-outer-search-window-\(edge.rawValue)")
        }

        let leading = try await render(edge: .leading)
        let trailing = try await render(edge: .trailing)
        #expect(leading.width == trailing.width && leading.height == trailing.height)
        #expect(leading.bytes != trailing.bytes, "PRSearchView adapts its edge padding to duoVerticalToolbarEdge")
    }

    // MARK: - Helpers

    private func verifyNoHorizontalOverflow(
        in window: DrawnWindow,
        context: String,
        ignoreHorizontalScrollers: Bool = false
    ) {
        #if os(iOS)
            let verticalScrollers = window.views(UIScrollView.self).filter { scroll in
                guard scroll.bounds.width > 0 else {
                    return false
                }
                if ignoreHorizontalScrollers, scroll.bounds.height < 80 {
                    return false
                }
                return true
            }
            for scroll in verticalScrollers {
                #expect(
                    scroll.contentSize.width <= scroll.bounds.width + 1,
                    "\(context): scroll view overflowed horizontally (\(scroll.contentSize.width) > \(scroll.bounds.width))"
                )
            }
        #endif
    }

    private static func makeSamplePRsModel() throws -> PRsModel {
        let detailJSON = try String(
            decoding: JSONSerialization.data(withJSONObject: [
                "url": "https://github.com/acme/web/pull/412", "head": "sample-412", "base": "main",
                "headBranch": "mona/checkout-retry", "author": ["login": "mona", "avatarUrl": NSNull()],
                "isAuthor": false, "body": "Adds retry.", "additions": 14, "deletions": 1, "changedFiles": 2,
                "reviewDecision": "REVIEW_REQUIRED", "mergeState": "CLEAN", "labels": [[String: Any]](),
                "checks": [[String: Any]](), "comments": ["nodes": [[String: Any]]()],
                "reviews": ["nodes": [[String: Any]]()], "reviewThreads": ["nodes": [[String: Any]]()],
                "title": "Show a retry button when checkout fails",
            ]),
            as: UTF8.self
        )
        let flaggedTicket = PRListTicket(
            key: "WEB-31", url: "https://linear.app/acme/issue/WEB-31", title: "Let shoppers retry a failed payment",
            state: "In Review", stateType: "started", assignee: "Alex Doe", labels: ["not-ready"], found: true
        )
        let first = PullRequestRow(
            repo: "acme/web", number: 412, title: "Show a retry button when checkout fails", head: "a", revision: "1",
            diff: .ready, detail: "1",
            status: PullRequestRow.Status(
                list: "review", author: "mona", checks: "failing", review: "required", merge: "behind",
                jaiReview: nil, jaiReviewedAt: nil
            ),
            ticket: flaggedTicket
        )
        let second = PullRequestRow(
            repo: "acme/api", number: 88, title: "Rate-limit the password reset endpoint", head: "b", revision: "1",
            diff: .ready, detail: "1",
            status: PullRequestRow.Status(
                list: "review", author: "hubot", checks: "passing", review: "approved", merge: "clean",
                jaiReview: nil, jaiReviewedAt: nil
            )
        )
        let third = PullRequestRow(
            repo: "acme/mobile", number: 57, title: "Keep the cart when the app closes", head: "c", revision: "1",
            diff: .ready, detail: "1",
            status: PullRequestRow.Status(
                list: "mine", author: "alex", checks: "passing", review: "required", merge: "clean",
                jaiReview: nil, jaiReviewedAt: nil
            )
        )
        let samples = PRSampleSet(
            samples: [
                .init(row: first, detail: detailJSON, diff: PRSamplePage.diff, keyLines: nil),
                .init(row: second, detail: detailJSON, diff: PRSamplePage.diff, keyLines: nil),
                .init(row: third, detail: detailJSON, diff: PRSamplePage.diff, keyLines: nil),
            ],
            mergedReviewed: [],
            mergedMine: [],
            answersOnPhone: true
        )
        let client = PRViewerClient(access: .offline, transport: UnexpectedTransport())
        return PRsModel(client: client, samples: samples, storage: .inMemory(), network: PRNetwork(isOnline: false))
    }

    private static func makeSampleSearchModel() -> PRSearchModel {
        let openRow = PullRequestRow(
            repo: "acme/checkout-service", number: 412,
            title: "Add exponential retry backoff for checkout payments",
            head: "a", revision: "1", diff: .ready, detail: "1",
            status: PullRequestRow.Status(
                list: "review", author: "mona", checks: "passing", review: "required", merge: "clean",
                jaiReview: nil, jaiReviewedAt: nil
            )
        )
        let secondRow = PullRequestRow(
            repo: "acme/billing-worker", number: 188,
            title: "Guard webhook signature verification against clock skew",
            head: "b", revision: "1", diff: .ready, detail: "1",
            status: PullRequestRow.Status(
                list: "review", author: "hubot", checks: "failing", review: "changes_requested", merge: "blocked",
                jaiReview: nil, jaiReviewedAt: nil
            )
        )
        let mergedRow = PullRequestRow(
            repo: "acme/design-system", number: 91,
            title: "Tighten compact button insets for narrow viewports",
            head: "c", revision: "1", diff: .ready, detail: "1",
            status: PullRequestRow.Status(
                list: "merged", author: "alex", checks: "passing", review: "approved", merge: "clean",
                jaiReview: nil, jaiReviewedAt: nil, mergedAt: "2026-11-28T10:00:00Z"
            )
        )
        let samples = PRSampleSet(
            samples: [
                .init(row: openRow, detail: "{}", diff: "", keyLines: nil),
                .init(row: secondRow, detail: "{}", diff: "", keyLines: nil),
            ],
            mergedReviewed: [mergedRow],
            mergedMine: [],
            answersOnPhone: true
        )
        let client = PRViewerClient(access: .offline, transport: UnexpectedTransport())
        return PRSearchModel(client: client, samples: samples, debounceDuration: .zero)
    }

    private struct UnexpectedTransport: HTTPTransport {
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            Issue.record("Unexpected network request: \(request.url?.absoluteString ?? "")")
            throw URLError(.badURL)
        }
    }
}
