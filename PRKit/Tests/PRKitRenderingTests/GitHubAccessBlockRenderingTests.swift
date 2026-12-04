import Foundation
@testable import PRKit
import PRKitCore
import PRKitDesign
import SwiftUI
import Testing

/// Settings' GitHub access block: connected orgs with status chips + Refresh + Manage CTA, empty state with Install
/// CTA, and checking state, rendered in light and dark mode on both iOS and macOS.
@MainActor
struct GitHubAccessBlockRenderingTests {
    private static let installURL = URL(string: "https://github.com/apps/prhub-app/installations/new")!
    private static let installations: [GitHubInstallation] = [
        GitHubInstallation(account: "alice", accountType: .user, installationID: 101, repositorySelection: .all),
        GitHubInstallation(
            account: "acme-org", accountType: .organization, installationID: 202,
            repositorySelection: .selected, repoCount: 4
        ),
        GitHubInstallation(
            account: "globex-org", accountType: .organization, installationID: 303,
            repositorySelection: .all, suspended: true
        ),
    ]

    @Test(arguments: [ColorScheme.light, .dark])
    func connectedAndEmptyAccessBlocksRenderCleanly(_ scheme: ColorScheme) async throws {
        let connected = GitHubAccessBlock(
            appName: "PRHub", installations: Self.installations, installURL: Self.installURL,
            onRefresh: {}
        )
        .padding(.bottom, Space.lg)
        .background(Color.groundPage)
        let connectedWindow = try DrawnWindow(connected, size: CGSize(width: 390, height: 420), in: scheme)
        defer { connectedWindow.close() }
        let connectedBitmap = try await connectedWindow.picture(named: "github-access-connected-\(scheme)")
        #expect(connectedBitmap.width > 0 && connectedBitmap.height > 0)

        let empty = GitHubAccessBlock(
            appName: "PRHub", installations: [], installURL: Self.installURL,
            onRefresh: {}
        )
        .padding(.bottom, Space.lg)
        .background(Color.groundPage)
        let emptyWindow = try DrawnWindow(empty, size: CGSize(width: 390, height: 260), in: scheme)
        defer { emptyWindow.close() }
        let emptyBitmap = try await emptyWindow.picture(named: "github-access-empty-\(scheme)")
        #expect(emptyBitmap.width > 0 && emptyBitmap.height > 0)
    }
}
