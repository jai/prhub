import Foundation
@testable import PRKit
import PRKitCore
import PRKitDesign
import SwiftUI
import Testing

/// Visual and layout verification for `PrChangeRequestBox` (PR list rows) and `PRChangeRequestCard` (PR detail page)
/// across all lifecycle states, light/dark modes, and Default + XXXL Dynamic Type sizes.
@MainActor
struct PRChangeRequestRenderingTests {
    private static let width: CGFloat = 390
    private static let scale: CGFloat = 2
    private static let now = Date(timeIntervalSince1970: 1_793_955_600) // 2026-11-06T09:00:00Z
    private static let requestedAt = "2026-11-05T20:00:00Z" // 13h ago
    private static let reRequestedAt = "2026-11-06T07:00:00Z" // 2h ago
    private static let checkedAt = "2026-11-06T08:45:00Z" // 15m ago

    private func render(
        _ view: some View, in scheme: ColorScheme, size: DynamicTypeSize = .large, width: CGFloat = Self.width
    ) throws -> (image: CGImage, bitmap: Bitmap) {
        let renderer = ImageRenderer(
            content: view
                .frame(width: width)
                .environment(\.colorScheme, scheme)
                .environment(\.dynamicTypeSize, size)
                .environment(\.loadsAuthorAvatars, false)
        )
        renderer.scale = Self.scale
        let image = try renderer.settledImage()
        return try (image, Bitmap(image))
    }

    private static func listRow(
        number: Int, title: String, author: String, info: PRChangeRequestInfo
    ) -> some View {
        // Non-openable URL so `PrListLink` draws its content directly without a Mac `NSButton` that `ImageRenderer`
        // cannot draw off-screen (same convention as `PRBotPeopleRenderingTests`).
        let status = PullRequestStatus(
            repo: "acme/mobile", number: number, url: "sample",
            title: title, state: .open, checks: .passing, merge: .blocked, review: .changesRequested
        )
        let pullRequest = PRListPullRequest(
            status: status, author: author, jaiReview: .changesRequested,
            jaiReviewedAt: info.requestedDate, jaiReviewRequested: info.reRequested,
            found: true, changeRequest: info
        )
        return PrListBlock(
            item: PRListItem(pullRequests: [pullRequest]),
            id: "\(number)", sentAt: now, now: now, folds: FoldSet()
        )
    }

    private static func sampleCheck(_ verdict: PRChangeRequestVerdict) -> PRChangeRequestCheck {
        let items: [PRChangeRequestCheck.Item] = switch verdict {
        case .addressed:
            [
                .init(
                    point: "Show all books when the search is empty",
                    status: .fixed,
                    note: "BookSearch returns the full catalog for a blank query."
                ),
                .init(
                    point: "Keep the selected sort order after clearing search",
                    status: .fixed,
                    note: "CatalogTests covers clearing a search while sorting by title."
                ),
            ]
        case .partlyFixed:
            [
                .init(
                    point: "Cap retry attempts at 3",
                    status: .open,
                    note: "No code change or reply addresses the unbounded retry loop in src/retry.ts."
                ),
                .init(
                    point: "Log retry backoff duration",
                    status: .fixed,
                    note: "Added structured retry_delay_ms field in src/retry.ts."
                ),
                .init(point: "Add a timeout", status: .replied, note: "The author deferred the timeout."),
            ]
        case .notAddressed:
            [
                .init(
                    point: "Verify migration runs safely on existing rows",
                    status: .open,
                    note: "Author replied it was tested manually, but no migration script or test appears in the diff."
                ),
                .init(point: "Verify the rollout", status: .unclear, note: "Rollout status is unavailable."),
            ]
        case .unclear: []
        }
        let summary = switch verdict {
        case .addressed:
            "Empty searches now show all books, and the list keeps its sort order."
        case .partlyFixed:
            "Added backoff logging, but the retry loop is still uncapped."
        case .notAddressed:
            "The migration still lacks a test on existing rows."
        case .unclear:
            "The review contained no specific requests."
        }
        return PRChangeRequestCheck(
            summary: summary, items: items, checkedAt: checkedAt,
            head: "504754b2bc3ce5db892dde980e4bc83b60ff7a68", checkKey: "0000000000000001",
            requestedChangesAt: requestedAt, reRequestedAt: reRequestedAt
        )
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func listRowRendersAllChangeRequestStatesCleanlyAndExpandsForVerdictAndXXXL(_ scheme: ColorScheme) throws {
        let waiting = PRChangeRequestInfo(requestedAt: Self.requestedAt, reRequested: false)
        let checking = PRChangeRequestInfo(
            requestedAt: Self.requestedAt, reRequested: true, reRequestedAt: Self.reRequestedAt,
            checkKey: "0000000000000001", check: .init(status: .checking)
        )
        let addressed = PRChangeRequestInfo(
            requestedAt: Self.requestedAt, reRequested: true, reRequestedAt: Self.reRequestedAt,
            checkKey: "0000000000000001",
            check: .init(status: .ready, verdict: .addressed, summary: "Fixed", checkedAt: Self.checkedAt)
        )
        let notAddressed = PRChangeRequestInfo(
            requestedAt: Self.requestedAt, reRequested: true, reRequestedAt: Self.reRequestedAt,
            checkKey: "0000000000000001",
            check: .init(status: .ready, verdict: .notAddressed, summary: "Open", checkedAt: Self.checkedAt)
        )
        let unclear = PRChangeRequestInfo(
            requestedAt: Self.requestedAt, reRequested: true, reRequestedAt: Self.reRequestedAt,
            checkKey: "0000000000000001",
            check: .init(status: .ready, verdict: .unclear, summary: "Unclear", checkedAt: Self.checkedAt)
        )
        let failed = PRChangeRequestInfo(
            requestedAt: Self.requestedAt, reRequested: true, reRequestedAt: Self.reRequestedAt,
            checkKey: "0000000000000001",
            check: .init(status: .failed, error: "Timed out")
        )

        let waitingRender = try render(
            Self.listRow(number: 56, title: "Keep cart on relaunch", author: "ada-l", info: waiting), in: scheme
        )
        let addressedRender = try render(
            Self.listRow(number: 57, title: "Keep cart on relaunch", author: "ada-l", info: addressed), in: scheme
        )
        let notAddressedRender = try render(
            Self.listRow(number: 58, title: "Keep cart on relaunch", author: "ada-l", info: notAddressed), in: scheme
        )
        let unclearRender = try render(
            Self.listRow(number: 59, title: "Keep cart on relaunch", author: "ada-l", info: unclear), in: scheme
        )
        let checkingRender = try render(
            Self.listRow(number: 60, title: "Keep cart on relaunch", author: "ada-l", info: checking), in: scheme
        )
        let failedRender = try render(
            Self.listRow(number: 61, title: "Keep cart on relaunch", author: "ada-l", info: failed), in: scheme
        )

        #expect(addressedRender.bitmap.height > waitingRender.bitmap.height)
        #expect(checkingRender.bitmap.height > waitingRender.bitmap.height)
        #expect(failedRender.bitmap.height > waitingRender.bitmap.height)
        let addressedVsNot = addressedRender.bitmap.bytes != notAddressedRender.bitmap.bytes
        let addressedVsUnclear = addressedRender.bitmap.bytes != unclearRender.bitmap.bytes
        #expect(addressedVsNot, "addressed and not-addressed rows render distinct pixels")
        #expect(addressedVsUnclear, "addressed and unclear rows render distinct pixels")

        let xxxlRender = try render(
            Self.listRow(number: 57, title: "Keep cart on relaunch", author: "ada-l", info: addressed),
            in: scheme, size: .accessibility5
        )
        #if os(iOS)
            #expect(xxxlRender.bitmap.height > addressedRender.bitmap.height)
        #else
            #expect(xxxlRender.bitmap.height >= addressedRender.bitmap.height)
        #endif
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func detailCardRendersAllStatesAndAdaptsToXXXL(_ scheme: ColorScheme) throws {
        let info = PRChangeRequestInfo(
            requestedAt: Self.requestedAt, reRequested: true, reRequestedAt: Self.reRequestedAt,
            checkKey: "0000000000000001", check: Self.sampleCheck(.addressed).summaryRow
        )
        let states: [PRChangeRequestCheckState] = [
            .checking,
            .ready(Self.sampleCheck(.addressed)),
            .ready(Self.sampleCheck(.partlyFixed)),
            .ready(Self.sampleCheck(.notAddressed)),
            .ready(Self.sampleCheck(.unclear)),
            .failed("The check timed out. Tap Recheck to try again."),
        ]
        var heights: [Int] = []
        for state in states {
            let card = PRChangeRequestCard(
                info: info, checkState: state, offersCheck: true, now: Self.now, onRecheck: {}
            )
            .padding(Space.lg)
            .background(Color.groundPage)
            let rendered = try render(card, in: scheme)
            #expect(rendered.bitmap.width > 0 && rendered.bitmap.height > 0)
            heights.append(rendered.bitmap.height)
        }
        // Ready card with breakdown items must be substantially taller than checking state.
        #expect(heights[1] > heights[0])

        let readyCard = PRChangeRequestCard(
            info: info, checkState: .ready(Self.sampleCheck(.addressed)), offersCheck: true, now: Self.now, onRecheck: {}
        )
        .padding(Space.lg)
        .background(Color.groundPage)
        let defaultReady = try render(readyCard, in: scheme, size: .large)
        let xxxlReady = try render(readyCard, in: scheme, size: .accessibility5)
        #expect(xxxlReady.bitmap.height > defaultReady.bitmap.height)

        let waitingCard = PRChangeRequestCard(
            info: PRChangeRequestInfo(requestedAt: Self.requestedAt, reRequested: false),
            checkState: .idle, offersCheck: true, now: Self.now, onRecheck: {}
        )
        .padding(Space.lg)
        .background(Color.groundPage)
        let waitingRender = try render(waitingCard, in: scheme)
        #expect(waitingRender.bitmap.height < defaultReady.bitmap.height)
    }

    /// Exports light + dark composite sample screenshots when `PRHUB_CHANGE_REQUEST_SHOT_DIR` is set.
    @Test(arguments: [ColorScheme.light, .dark])
    func exportVisualProofWhenRequested(_ scheme: ColorScheme) throws {
        guard let outputDir = ProcessInfo.processInfo.environment["PRHUB_CHANGE_REQUEST_SHOT_DIR"],
              !outputDir.isEmpty
        else {
            return
        }
        let suffix = scheme == .light ? "light" : "dark"
        let dir = URL(fileURLWithPath: outputDir, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let listImage = try render(Self.proofListSheet(), in: scheme).image
        try listImage.png().write(to: dir.appendingPathComponent("pr-list-change-request-\(suffix).png"))

        let width = ProcessInfo.processInfo.environment["PRHUB_CHANGE_REQUEST_SHOT_WIDTH"]
            .flatMap(Double.init).map { CGFloat($0) } ?? Self.width
        let detailImage = try render(Self.proofDetailSheet(), in: scheme, width: width).image
        try detailImage.png().write(to: dir.appendingPathComponent("pr-detail-change-request-\(suffix).png"))
        for (name, card) in Self.proofCards {
            let image = try render(card.padding(Space.lg).background(Color.groundPage), in: scheme, width: width).image
            try image.png().write(to: dir.appendingPathComponent("\(name)-\(suffix).png"))
        }
    }

    private static func proofListSheet() -> some View {
        VStack(spacing: Space.sm) {
            listRow(
                number: 57, title: "fix: Keep the cart when the app is closed", author: "ada-l",
                info: PRChangeRequestInfo(
                    requestedAt: requestedAt, reRequested: true, reRequestedAt: reRequestedAt,
                    checkKey: "0000000000000001", check: sampleCheck(.addressed).summaryRow
                )
            )
            listRow(
                number: 88, title: "fix: Cap retry attempts on checkout webhook", author: "mona",
                info: PRChangeRequestInfo(
                    requestedAt: requestedAt, reRequested: true, reRequestedAt: reRequestedAt,
                    checkKey: "0000000000000001", check: sampleCheck(.notAddressed).summaryRow
                )
            )
            listRow(
                number: 91, title: "chore: Backfill archival timestamp column", author: "grace-h",
                info: PRChangeRequestInfo(
                    requestedAt: requestedAt, reRequested: true, reRequestedAt: reRequestedAt,
                    checkKey: "0000000000000001", check: sampleCheck(.unclear).summaryRow
                )
            )
            listRow(
                number: 94, title: "feat: Debounce filter bar search query", author: "linus",
                info: PRChangeRequestInfo(
                    requestedAt: requestedAt, reRequested: true, reRequestedAt: reRequestedAt,
                    checkKey: "0000000000000001", check: .init(status: .checking)
                )
            )
            listRow(
                number: 96, title: "refactor: Split session token parser", author: "alex",
                info: PRChangeRequestInfo(requestedAt: requestedAt, reRequested: false)
            )
        }
        .padding(.vertical, Space.sm)
        .background(Color.groundList)
    }

    private static var proofCards: [(String, PRChangeRequestCard)] {
        let info = PRChangeRequestInfo(
            requestedAt: requestedAt, reRequested: true, reRequestedAt: reRequestedAt,
            checkKey: "0000000000000001", check: sampleCheck(.addressed).summaryRow
        )
        return [
            ("addressed", PRChangeRequestCard(
                info: info, checkState: .ready(sampleCheck(.addressed)),
                offersCheck: true, now: now, onRecheck: {}
            )),
            ("partly-fixed", PRChangeRequestCard(
                info: info.with(check: sampleCheck(.partlyFixed).summaryRow),
                checkState: .ready(sampleCheck(.partlyFixed)),
                offersCheck: true, now: now, onRecheck: {}
            )),
            ("not-addressed", PRChangeRequestCard(
                info: info.with(check: sampleCheck(.notAddressed).summaryRow),
                checkState: .ready(sampleCheck(.notAddressed)),
                offersCheck: true, now: now, onRecheck: {}
            )),
            ("pending", PRChangeRequestCard(
                info: info.with(check: .init(status: .checking)), checkState: .checking,
                offersCheck: true, now: now, onRecheck: {}
            )),
            ("failed", PRChangeRequestCard(
                info: info.with(check: .init(status: .failed, error: "The check timed out.")),
                checkState: .failed("The check timed out. Tap Recheck to try again."),
                offersCheck: true, now: now, onRecheck: {}
            )),
            ("no-rerequest", PRChangeRequestCard(
                info: PRChangeRequestInfo(requestedAt: requestedAt, reRequested: false),
                checkState: .idle, offersCheck: true, now: now, onRecheck: {}
            )),
        ]
    }

    private static func proofDetailSheet() -> some View {
        VStack(spacing: Space.md) {
            ForEach(proofCards, id: \.0) { _, card in
                card
            }
        }
        .padding(Space.lg)
        .background(Color.groundPage)
    }
}
