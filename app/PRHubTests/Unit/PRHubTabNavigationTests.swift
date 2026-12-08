import FeatureKit
import Foundation
@testable import PRHubCore
@testable import PRKit
import SwiftUI
import Testing

/// Re-selection detection and per-tab reset hooks across every `PRHubTab`.
@MainActor
struct PRHubTabNavigationTests {
    private let resources = UnitResources()
    private static let sampleRef = PullRequestRef(repo: "acme/web", number: 412)

    @Test func selectionBindingDistinguishesTabSwitchFromReselection() {
        var current = PRHubTab.prs
        var switchedTo: [PRHubTab] = []
        var reselected: [PRHubTab] = []

        let binding = tabSelectionBinding(
            get: { current },
            set: { next in
                current = next
                switchedTo.append(next)
            },
            onReselect: { tab in
                reselected.append(tab)
            }
        )

        binding.wrappedValue = .search
        #expect(current == .search)
        #expect(switchedTo == [.search])
        #expect(reselected.isEmpty)

        binding.wrappedValue = .search
        #expect(current == .search)
        #expect(switchedTo == [.search])
        #expect(reselected == [.search])

        binding.wrappedValue = .settings
        #expect(current == .settings)
        #expect(switchedTo == [.search, .settings])
        #expect(reselected == [.search])
    }

    @Test func switchingTabsPreservesEveryTabsStack() {
        let environment = resources.paired(features: [.search, .feedback])
        let navigation = environment.navigation
        let session = environment.prs.model.session(for: Self.sampleRef, source: .list)

        environment.prs.navigation.routes = PRRoute.opening(session, showsDiff: true)
        navigation.searchPath.append("pushed-search")
        navigation.feedbackChat = FeedbackOpenRequest(chat: "sample-chat-1")
        navigation.settingsPath.append("pushed-settings")

        navigation.tabSelection.wrappedValue = .search
        navigation.tabSelection.wrappedValue = .feedback
        navigation.tabSelection.wrappedValue = .settings
        navigation.tabSelection.wrappedValue = .prs

        #expect(navigation.selectedTab == .prs)
        #expect(environment.prs.openCount == 2)
        #expect(navigation.searchPath.count == 1)
        #expect(navigation.feedbackChat?.chat == "sample-chat-1")
        #expect(navigation.settingsPath.count == 1)
        for tab in PRHubTab.allCases {
            #expect(navigation.resetToken(for: tab) == 0, "tab switch must not reset \(tab)")
            #expect(navigation.scrollToTopToken(for: tab) == 0, "tab switch must not scroll \(tab)")
        }
    }

    /// Table-driven over every `PRHubTab`: fails if a new tab is added without a reset hook, and verifies re-tapping
    /// any tab clears that tab's own pushed state while leaving every other tab untouched.
    @Test(arguments: PRHubTab.allCases)
    func reselectingEachTabClearsOnlyThatTab(tab: PRHubTab) {
        let environment = resources.paired(features: [.search, .feedback])
        let navigation = environment.navigation
        let session = environment.prs.model.session(for: Self.sampleRef, source: .list)

        #expect(navigation.hasResetHook(for: tab), "\(tab) must register a reset hook")

        environment.prs.navigation.routes = PRRoute.opening(session, showsDiff: true)
        navigation.searchPath.append("pushed-search")
        navigation.feedbackChat = FeedbackOpenRequest(chat: "sample-chat-1")
        navigation.settingsPath.append("pushed-settings")
        navigation.settingsSection = .linear

        navigation.selectedTab = tab
        navigation.tabSelection.wrappedValue = tab

        #expect(navigation.selectedTab == tab)
        #expect(navigation.resetToken(for: tab) == 1)
        assertCleared(tab, in: environment)

        for other in PRHubTab.allCases where other != tab {
            #expect(navigation.resetToken(for: other) == 0, "re-selecting \(tab) must not reset \(other)")
            #expect(navigation.scrollToTopToken(for: other) == 0, "re-selecting \(tab) must not scroll \(other)")
            assertPreserved(other, in: environment)
        }
    }

    @Test func reselectingAtRootRequestsScrollToTopOnlyWhenAlreadyAtRoot() {
        let environment = resources.paired(features: [.search, .feedback])
        let navigation = environment.navigation
        let session = environment.prs.model.session(for: Self.sampleRef, source: .list)

        // PRs: first re-tap pops pushed PR without scrolling; second re-tap at root scrolls to top.
        environment.prs.navigation.routes = [.pullRequest(session)]
        navigation.selectedTab = .prs
        navigation.tabSelection.wrappedValue = .prs
        #expect(environment.prs.openCount == 0)
        #expect(environment.prs.navigation.scrollToTopToken == 0)

        navigation.tabSelection.wrappedValue = .prs
        #expect(environment.prs.navigation.scrollToTopToken == 1)

        // Search: first re-tap clears pushed path without scrolling; second re-tap at root scrolls to top.
        navigation.searchPath.append("pushed-search")
        navigation.selectedTab = .search
        navigation.tabSelection.wrappedValue = .search
        #expect(navigation.searchPath.isEmpty)
        #expect(navigation.scrollToTopToken(for: .search) == 0)

        navigation.tabSelection.wrappedValue = .search
        #expect(navigation.scrollToTopToken(for: .search) == 1)

        // Settings: first re-tap clears pushed path without scrolling; second re-tap at root scrolls to top.
        navigation.settingsPath.append("pushed-settings")
        navigation.selectedTab = .settings
        navigation.tabSelection.wrappedValue = .settings
        #expect(navigation.settingsPath.isEmpty)
        #expect(navigation.scrollToTopToken(for: .settings) == 0)

        navigation.tabSelection.wrappedValue = .settings
        #expect(navigation.scrollToTopToken(for: .settings) == 1)

        // Feedback: leaves scroll-to-top alone because FeedbackKit owns its list scroll stabilizer.
        navigation.selectedTab = .feedback
        navigation.tabSelection.wrappedValue = .feedback
        #expect(navigation.resetToken(for: .feedback) == 1)
        #expect(navigation.scrollToTopToken(for: .feedback) == 0)
    }

    @Test func deepLinksAndNotificationsDoNotTriggerReselectionReset() {
        let environment = resources.paired(features: [.search, .feedback])
        let navigation = environment.navigation

        navigation.selectedTab = .prs
        navigation.showPullRequest(Self.sampleRef)
        #expect(environment.prs.navigation.pending?.link == PRLink(ref: Self.sampleRef))
        #expect(navigation.resetToken(for: .prs) == 0)

        navigation.selectedTab = .feedback
        environment.openFeedbackChat("sample-chat-2")
        #expect(navigation.feedbackChat?.chat == "sample-chat-2")
        #expect(navigation.resetToken(for: .feedback) == 0)

        navigation.selectedTab = .settings
        navigation.showLinearSettings()
        #expect(navigation.settingsSection == .linear)
        #expect(navigation.resetToken(for: .settings) == 0)
    }

    private func assertCleared(_ tab: PRHubTab, in environment: PRHubEnvironment) {
        switch tab {
        case .prs:
            #expect(environment.prs.openCount == 0)
        case .search:
            #expect(environment.navigation.searchPath.isEmpty)
        case .feedback:
            #expect(environment.navigation.feedbackChat == nil)
        case .settings:
            #expect(environment.navigation.settingsPath.isEmpty)
            #expect(environment.navigation.settingsSection == nil)
        }
    }

    private func assertPreserved(_ tab: PRHubTab, in environment: PRHubEnvironment) {
        switch tab {
        case .prs:
            #expect(environment.prs.openCount == 2)
        case .search:
            #expect(environment.navigation.searchPath.count == 1)
        case .feedback:
            #expect(environment.navigation.feedbackChat?.chat == "sample-chat-1")
        case .settings:
            #expect(environment.navigation.settingsPath.count == 1)
            #expect(environment.navigation.settingsSection == .linear)
        }
    }
}
