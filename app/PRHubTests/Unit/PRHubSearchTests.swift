import Foundation
@testable import PRHubCore
import PRKit
import PRKitTestSupport
import Testing

@MainActor
struct PRHubSearchTests {
    private let resources = UnitResources()

    @Test func deviceConfigDecodesSearchFeatureFlag() throws {
        let raw = Data(#"{"features":{"search":true,"webhooks":true},"login":"octocat"}"#.utf8)
        let config = try JSONDecoder().decode(DeviceConfig.self, from: raw)
        #expect(config.isOn(.search))
        #expect(config.isOn(.webhooks))
        #expect(!config.isOn(.feedback))
    }

    @Test func openingASearchResultSelectsThePRsTab() {
        let environment = resources.environment()
        environment.navigation.selectedTab = .search
        #expect(environment.navigation.selectedTab == .search)

        let ref = PullRequestRef(repo: "acme/web", number: 412)
        environment.navigation.showPullRequest(ref)
        #expect(environment.navigation.selectedTab == .prs)
    }

    @Test func sampleEnvironmentProvidesIndexedSearchResults() async throws {
        let environment = resources.environment()
        environment.startSample()
        let sample = try #require(environment.sample)
        await sample.search.loadIfNeeded()
        #expect(sample.search.indexedCount > 0)
        #expect(!sample.search.items.isEmpty)
    }
}
