import FeatureKit
import Foundation
import Observation
import PRKit
import SwiftUI

public enum PRHubTab: Hashable, Sendable, CaseIterable {
    case prs
    /// Full-text search over the user's D1 PR index (`features.search`).
    case search
    /// The Worker's feature requests, when it serves them (`features.feedback`).
    case feedback
    case settings
}

/// A part of Settings that something else opens Settings at.
public enum PRHubSettingsSection: Hashable, Sendable {
    case ai
    case linear
}

/// Reusable tab-selection binding wrapper: selecting another tab updates `selectedTab` while preserving every tab's
/// navigation stack; re-selecting the already-active tab calls `onReselect` instead.
@MainActor
public func tabSelectionBinding<Tab: Equatable>(
    get: @escaping @MainActor () -> Tab,
    set: @escaping @MainActor (Tab) -> Void,
    onReselect: @escaping @MainActor (Tab) -> Void
) -> Binding<Tab> {
    Binding(
        get: get,
        set: { next in
            if next == get() {
                onReselect(next)
            } else {
                set(next)
            }
        }
    )
}

/// Which tab shows, each tab's navigation reset hook, and cross-tab links/alerts.
@MainActor
@Observable
public final class PRHubNavigation {
    public var selectedTab: PRHubTab = .prs
    /// Pushed screens in the Search tab's `NavigationStack`.
    public var searchPath = NavigationPath()
    /// Pushed screens in the Settings tab's `NavigationStack`.
    public var settingsPath = NavigationPath()
    /// Where Settings scrolls to when it next shows; Settings clears it once there.
    public var settingsSection: PRHubSettingsSection?
    /// The feedback chat a tapped push asked for, until Feedback leaves the screen: Feedback opens on it
    /// (`FeedbackRequestsView.opening`).
    public var feedbackChat: FeedbackOpenRequest?
    /// Monotonic counter bumped each time a tab's reset hook fires, so views with internal stacks (such as Feedback)
    /// can pop to root.
    private var resetTokens: [PRHubTab: Int] = [:]
    /// Monotonic counter bumped when a tab is re-selected while already at its root, asking its root scroll view to
    /// scroll to the top.
    private var scrollToTopTokens: [PRHubTab: Int] = [:]
    /// Per-tab reset hooks registered once for every `PRHubTab`. Stored as a table so adding a new tab without a hook
    /// fails the table-driven unit tests over `PRHubTab.allCases`.
    @ObservationIgnored private var resetHooks: [PRHubTab: @MainActor () -> Void] = [:]
    @ObservationIgnored private weak var pullRequests: PRKitController?

    init(pullRequests: PRKitController) {
        self.pullRequests = pullRequests
        resetHooks = [
            .prs: { [weak self] in self?.resetPullRequestsTab() },
            .search: { [weak self] in self?.resetSearchTab() },
            .feedback: { [weak self] in self?.resetFeedbackTab() },
            .settings: { [weak self] in self?.resetSettingsTab() },
        ]
    }

    /// Selection binding for `TabView`: switches tabs cleanly and triggers the active tab's reset hook on re-tap.
    public var tabSelection: Binding<PRHubTab> {
        tabSelectionBinding(
            get: { self.selectedTab },
            set: { self.selectedTab = $0 },
            onReselect: { self.reselect($0) }
        )
    }

    /// Runs the reset-to-root hook for `tab` without touching any other tab's state.
    public func reselect(_ tab: PRHubTab) {
        resetHooks[tab]?()
    }

    /// Whether `tab` has a registered reset hook (verified for every case of `PRHubTab.allCases` in unit tests).
    func hasResetHook(for tab: PRHubTab) -> Bool {
        resetHooks[tab] != nil
    }

    /// Current reset counter for `tab`.
    public func resetToken(for tab: PRHubTab) -> Int {
        resetTokens[tab] ?? 0
    }

    /// Current scroll-to-top counter for `tab` (incremented when re-selected at root).
    public func scrollToTopToken(for tab: PRHubTab) -> Int {
        scrollToTopTokens[tab] ?? 0
    }

    /// Settings at Linear: where a ticket line that says "Connect Linear to see this ticket" goes.
    public func showLinearSettings() {
        settingsSection = .linear
        selectedTab = .settings
    }

    /// A Settings link, with an optional jump to the hosted account's AI block.
    @discardableResult
    public func openSettingsLink(_ url: URL) -> Bool {
        switch url {
        case PRHubBuild.aiSettingsURL:
            if !settingsPath.isEmpty {
                settingsPath = NavigationPath()
            }
            settingsSection = .ai
        case PRHubBuild.settingsURL:
            break
        default:
            return false
        }
        selectedTab = .settings
        return true
    }

    public func showPullRequest(_ ref: PullRequestRef) {
        pullRequests?.open(ref)
        selectedTab = .prs
    }

    /// Opens the Feedback tab (or Feedback window on macOS) at its list, clearing any prior deep-linked chat.
    func showFeedback() {
        feedbackChat = nil
        selectedTab = .feedback
    }

    /// A tapped push or deep link of a feedback chat: Feedback, on that chat. Each call mints a fresh request, so
    /// re-opening the same chat navigates to it again.
    func showFeedbackChat(_ chat: String) {
        feedbackChat = FeedbackOpenRequest(chat: chat)
        selectedTab = .feedback
    }

    /// A tapped alert's PR, with the row it carried.
    func showAlert(_ ref: PullRequestRef, row: PullRequestRow?) {
        pullRequests?.open(alert: ref, row: row)
        selectedTab = .prs
    }

    private func resetPullRequestsTab() {
        resetTokens[.prs, default: 0] &+= 1
        pullRequests?.popToRoot()
    }

    private func resetSearchTab() {
        resetTokens[.search, default: 0] &+= 1
        if searchPath.isEmpty {
            scrollToTopTokens[.search, default: 0] &+= 1
        } else {
            searchPath = NavigationPath()
        }
    }

    private func resetFeedbackTab() {
        resetTokens[.feedback, default: 0] &+= 1
        feedbackChat = nil
    }

    private func resetSettingsTab() {
        resetTokens[.settings, default: 0] &+= 1
        settingsSection = nil
        if settingsPath.isEmpty {
            scrollToTopTokens[.settings, default: 0] &+= 1
        } else {
            settingsPath = NavigationPath()
        }
    }
}
