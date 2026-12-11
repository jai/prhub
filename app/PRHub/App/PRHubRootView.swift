import FeatureKit
import PRHubCore
import PRKit
import PRKitDesign
import SwiftUI

/// PRHub's window: onboarding until the phone is signed in with GitHub or paired with a pr-worker, then the PRs and
/// Settings, or Sign in again once the hosted Worker says GitHub signed the person out. "Try with sample PRs" shows the
/// same tabs over the samples, until Settings' way back. A setup link opened from anywhere arrives here.
struct PRHubRootView: View {
    let environment: PRHubEnvironment
    @Environment(\.scenePhase) private var scenePhase

    fileprivate enum Screen {
        case onboarding, samples, signedOut, tabs
    }

    private var screen: Screen {
        if environment.sample != nil {
            return .samples
        }
        if environment.connection.showsOnboarding {
            return .onboarding
        }
        return environment.connection.needsSignInAgain ? .signedOut : .tabs
    }

    var body: some View {
        let connection = environment.connection
        Group {
            switch screen {
            case .onboarding:
                OnboardingView(
                    connection: connection,
                    signIn: { Task { await environment.signIn() } },
                    trySamples: connection.build.samples ? { environment.startSample() } : nil
                )
                #if os(macOS)
                .macTextScaled()
                #endif
                .transition(.opacity)
            case .signedOut:
                SignedOutView(environment: environment)
                #if os(macOS)
                    .macTextScaled()
                #endif
                    .transition(.opacity)
            case .samples:
                if let sample = environment.sample {
                    PRHubTabs(
                        environment: sample, endSample: { Task { await environment.leaveSample() } },
                        signIn: connection
                    )
                    .transition(.opacity)
                }
            case .tabs:
                PRHubTabs(environment: environment, endSample: nil)
                    .transition(.opacity)
            }
        }
        .animation(AppMotion.swap, value: screen)
        .recordsScreen(screen.analyticsScreen, environment.usage)
        .sensoryFeedback(.success, trigger: connection.showsOnboarding) { wasShowing, isShowing in
            wasShowing && !isShowing && connection.isPaired
        }
        .onOpenURL { url in
            if url == PRHubBuild.settingsURL {
                environment.navigation.selectedTab = .settings
                return
            }
            if environment.openPullRequestLink(url) {
                return
            }
            if environment.openFeedbackLink(url) {
                return
            }
            guard (try? SetupLink.parse(url.absoluteString)) != nil else {
                return
            }
            // A setup link ends the samples: it is the user's own Worker.
            if environment.sample != nil {
                environment.endSample()
            }
            connection.open(url)
        }
        .alert(
            "Already connected",
            isPresented: Binding(
                get: { connection.ignoredLinkHost != nil },
                set: {
                    if !$0 {
                        connection.ignoredLinkHost = nil
                    }
                }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("This \(AppIdentity.deviceName) is connected to "
                + "\(connection.ignoredLinkHost ?? "a pr-worker"). "
                + "To use another one, tap Disconnect in Settings first.")
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                Task { await environment.becameActive() }
            }
        }
        // Just paired: the first list, and the push token if the Worker pushes.
        .onChange(of: connection.needsSignInAgain) { wasSignedOut, isSignedOut in
            // Signed in again: the list, as after a first sign-in.
            if wasSignedOut, !isSignedOut, connection.isPaired {
                Task { await environment.prs.refresh(.foreground) }
            }
        }
        .onChange(of: connection.showsOnboarding) { _, isShowing in
            if !isShowing {
                Task {
                    await environment.prs.refresh(.foreground)
                    await environment.offerAlertsIfDue()
                }
            }
        }
    }
}

/// The PRs, Feedback when the Worker serves it, and Settings, over a paired Worker or over the samples. `endSample` is
/// Settings' way back from the samples.
private struct PRHubTabs: View {
    let environment: PRHubEnvironment
    let endSample: (() -> Void)?
    /// Over the samples, the connection their Sign in with GitHub signs in: its work and its failure show there.
    var signIn: WorkerConnection?

    var body: some View {
        container
            .readableContentWidth()
            .prKitEnvironment(environment.prs)
            // A Worker that starts or stops naming FeedbackKit's direct root, or another account, moves Feedback to
            // that path.
            .onChange(of: environment.feedbackPathWanted) { environment.followFeedbackPath() }
            // Feedback's badge: the chats with a question not answered yet, read at launch and at each foreground.
            .feedbackAttention(environment.badgedFeedback)
            .alertsOffer(environment.alertPermission)
            .updateOffer(environment.update)
            .environment(\.loadsAuthorAvatars, !environment.isSample)
            .environment(\.connectLinear, connectLinear)
            .recordsScreen(environment.navigation.selectedTab.analyticsScreen, environment.usage)
    }

    /// A hosted account without Linear: a PR's ticket says to connect it, and opens Settings at Linear.
    private var connectLinear: ConnectLinear? {
        guard environment.connection.config?.offersLinearConnection == true else {
            return nil
        }
        return ConnectLinear { [navigation = environment.navigation] in navigation.showLinearSettings() }
    }

    /// The phone's tab bar; the Mac's window is the PRs, with Settings a window of its own (`PRHubMacSettings`).
    @ViewBuilder private var container: some View {
        #if os(macOS)
            PRHubMacWindow(environment: environment)
                .prKitOfflineBanner(environment.prs)
        #else
            tabBar
        #endif
    }

    #if os(iOS)
        private var tabs: [PRHubTab] {
            var shown: [PRHubTab] = [.prs]
            if environment.connection.config?.isOn(.search) == true || environment.isSample {
                shown.append(.search)
            }
            if environment.connection.config?.isOn(.feedback) == true {
                shown.append(.feedback)
            }
            shown.append(.settings)
            return shown
        }

        /// What the Feedback tab says of its badge: iOS 26 reads no badge out of a tab (iOS 27 says "1 item"), so
        /// VoiceOver heard nothing of it. Nothing with no chat waiting.
        private static func badgeWords(_ count: Int) -> String {
            count > 0 ? "\(count) \(count == 1 ? "needs" : "need") you" : ""
        }

        private var tabBar: some View {
            @Bindable var navigation = environment.navigation
            let tabs = tabs
            return TabView(selection: navigation.tabSelection) {
                Tab("PRs", systemImage: "arrow.triangle.pull", value: PRHubTab.prs) {
                    PRKitRoot(environment.prs)
                        .compactWidthForUITests()
                        .prKitOfflineBanner(environment.prs)
                }
                .accessibilityIdentifier(PRHubTab.prs.identifier)
                if tabs.contains(.search) {
                    Tab("Search", systemImage: AppIcon.search.symbol, value: PRHubTab.search) {
                        NavigationStack(path: $navigation.searchPath) {
                            PRSearchView(model: environment.search) { ref in
                                environment.navigation.showPullRequest(ref)
                            }
                            .scrollToTop(on: navigation.scrollToTopToken(for: .search))
                        }
                        .observingDuoVerticalToolbarEdge()
                        .prKitOfflineBanner(environment.prs)
                    }
                    .accessibilityIdentifier(PRHubTab.search.identifier)
                }
                if tabs.contains(.feedback) {
                    Tab("Feedback", systemImage: AppIcon.conversation.symbol, value: PRHubTab.feedback) {
                        FeatureRequestsView(model: environment.feedback)
                            // A tapped push's chat, for as long as Feedback stays on screen.
                            .opening(navigation.feedbackChat)
                            // The view keeps its first model: another path's model is another view.
                            .id(ObjectIdentifier(environment.feedback))
                            .background(TabNavigationPopBridge(resetToken: navigation.resetToken(for: .feedback)))
                            .prKitOfflineBanner(environment.prs)
                    }
                    .accessibilityIdentifier(PRHubTab.feedback.identifier)
                    .badge(environment.feedback.needsAttentionCount)
                    .accessibilityValue(Self.badgeWords(environment.feedback.needsAttentionCount))
                }
                Tab("Settings", systemImage: AppIcon.settings.symbol, value: PRHubTab.settings) {
                    PRHubSettingsView(environment: environment, endSample: endSample, signIn: signIn)
                        .prKitOfflineBanner(environment.prs)
                }
                .accessibilityIdentifier(PRHubTab.settings.identifier)
            }
            .askStatusBar(environment.prs, isShowing: navigation.selectedTab == .prs)
            .background(TabBarIdentifiers(identifiers: tabs.map(\.identifier)))
            // Leaving Feedback ends a push's request: the tab next opens where it was left.
            .onChange(of: navigation.selectedTab) { _, tab in
                if tab != .feedback {
                    navigation.feedbackChat = nil
                }
            }
            // A Worker that stops serving Feedback under it: the PRs instead.
            .onChange(of: tabs, initial: true) { _, tabs in
                if !tabs.contains(navigation.selectedTab) {
                    navigation.selectedTab = .prs
                }
            }
        }
    #endif
}

private extension View {
    #if os(iOS)
        /// A PR's live Ask AI chat in the tab bar's bottom accessory, on that PR's pages only (Jai's pick): a spinner
        /// and what the agent is doing, then Answer ready. Before iOS 26.1 an accessory can't be taken away, so there
        /// the toolbar's Ask AI button says it alone.
        @ViewBuilder func askStatusBar(_ kit: PRKitController, isShowing: Bool) -> some View {
            if #available(iOS 26.1, *) {
                tabViewBottomAccessory(isEnabled: isShowing && kit.hasAskActivityOnScreen) {
                    PRAskStatusBar(kit)
                }
            } else {
                self
            }
        }

        /// A Debug run's `-PRHubCompactWidth`: a narrow Split View's size class, which a UI test can't make with the
        /// window. Set on the window, so the screens a stack pushes have it too.
        func compactWidthForUITests() -> some View {
            #if DEBUG
                onAppear {
                    guard PRHubFixtureLaunch.forcesCompactWidth else {
                        return
                    }
                    for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                        scene.windows.forEach { $0.traitOverrides.horizontalSizeClass = .compact }
                    }
                }
            #else
                self
            #endif
        }
    #endif

    /// Update available: a newer build on TestFlight. Update opens TestFlight on PRHub; Later skips that build.
    func updateOffer(_ update: PRHubUpdate) -> some View {
        modifier(UpdateOffer(update: update))
    }

    /// The one offer to turn on review alerts, over the PRs, before the system asks.
    func alertsOffer(_ permission: PRHubAlertPermission) -> some View {
        @Bindable var permission = permission
        return alert("Get review alerts?", isPresented: $permission.isOffering) {
            Button("Not now", role: .cancel) { permission.decline() }
            Button("Turn on") { Task { await permission.ask() } }
                .keyboardShortcut(.defaultAction)
        } message: {
            Text("PRHub tells you when someone asks for your review, and a tap opens the PR. You can change this in "
                + "Settings.")
        }
    }
}

private struct UpdateOffer: ViewModifier {
    let update: PRHubUpdate
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        let offered = update.offered
        content.alert(
            "Update available: PRHub \(offered?.version ?? "") (\(offered?.build ?? ""))",
            isPresented: Binding(get: { update.offered != nil }, set: {
                if !$0 {
                    update.later()
                }
            })
        ) {
            Button("Later", role: .cancel) { update.later() }
            Button("Update") {
                update.update()
                openURL(PRHubUpdate.testFlightURL) { update.opened(accepted: $0) }
            }
            .keyboardShortcut(.defaultAction)
        } message: {
            Text("TestFlight has a newer build of PRHub.")
        }
    }
}

private extension PRHubRootView.Screen {
    /// The tabs report their own.
    var analyticsScreen: AnalyticsScreen? {
        switch self {
        case .onboarding: .onboarding
        case .samples: .samples
        case .signedOut: .signedOut
        case .tabs: nil
        }
    }
}

private extension PRHubTab {
    var analyticsScreen: AnalyticsScreen {
        switch self {
        case .prs: .prs
        case .search: .search
        case .feedback: .feedback
        case .settings: .settings
        }
    }

    #if os(iOS)
        /// The tab's accessibility identifier, which the UI tests reach it by (`PRHubPlace`).
        var identifier: String {
            switch self {
            case .prs: "prhub-tab-prs"
            case .search: "prhub-tab-search"
            case .feedback: "prhub-tab-feedback"
            case .settings: "prhub-tab-settings"
            }
        }
    #endif
}

#if os(iOS)
    /// The tabs' accessibility identifiers on a phone's tab bar buttons. `Tab`'s `accessibilityIdentifier` reaches an iPad's
    /// tabs at the top but not a phone's tab bar, whose buttons come from the `UITabBarController`'s items, so this sets
    /// them on the items, in the tabs' order.
    private struct TabBarIdentifiers: UIViewRepresentable {
        let identifiers: [String]

        func makeUIView(context _: Context) -> Probe {
            Probe(identifiers: identifiers)
        }

        func updateUIView(_ probe: Probe, context _: Context) {
            probe.identifiers = identifiers
            probe.apply()
        }

        final class Probe: UIView {
            var identifiers: [String]

            init(identifiers: [String]) {
                self.identifiers = identifiers
                super.init(frame: .zero)
            }

            required init?(coder _: NSCoder) {
                nil
            }

            /// After this turn of the run loop: the tab bar controller is not in the window yet when the probe is.
            override func didMoveToWindow() {
                super.didMoveToWindow()
                DispatchQueue.main.async { [weak self] in self?.apply() }
            }

            func apply() {
                guard let window else {
                    return
                }
                var controllers = [window.rootViewController].compactMap(\.self)
                while let controller = controllers.popLast() {
                    if let tabs = controller as? UITabBarController {
                        for (item, identifier) in zip(tabs.tabBar.items ?? [], identifiers) {
                            item.accessibilityIdentifier = identifier
                        }
                        return
                    }
                    controllers += controller.children
                }
            }
        }
    }
#endif
