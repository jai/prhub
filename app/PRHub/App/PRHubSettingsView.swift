import PRHubCore
import SwiftUI
#if os(iOS)
    import UIKit
#endif

/// PRHub's one other screen. Signed in with GitHub: the account, where the GitHub App is installed, the person's own
/// Anthropic key, Sign out and Delete Account. Paired with a pr-worker: that Worker, what it serves
/// (`GET /device/config`) and Disconnect. Over the samples: what they are, and the way back to onboarding. The diff's
/// font and the version always.
struct PRHubSettingsView: View {
    let environment: PRHubEnvironment
    /// Back from the samples to onboarding; nil over a paired Worker.
    var endSample: (() -> Void)?
    /// Over the samples, the connection that "Sign in with GitHub" signs in.
    var signIn: WorkerConnection?
    @Environment(\.openURL) private var openURL
    @State private var confirmsDisconnect = false
    @State private var confirmsDelete = false
    @State private var signingOut = false
    @State private var scrollPosition = ScrollPosition(edge: .top)

    private var connection: WorkerConnection {
        environment.connection
    }

    var body: some View {
        #if os(iOS)
            @Bindable var navigation = environment.navigation
            return NavigationStack(path: $navigation.settingsPath) { page }
        #else
            // A window of its own on the Mac (`PRHubMacSettings`), with nothing to push.
            page
        #endif
    }

    private var page: some View {
        ScrollViewReader { scroller in
            settingsScroll
                .scrollPosition($scrollPosition)
                .onChange(of: environment.navigation.settingsSection, initial: true) { _, section in
                    guard let section else {
                        return
                    }
                    withAnimation(AppMotion.fold) { scroller.scrollTo(section, anchor: .top) }
                    environment.navigation.settingsSection = nil
                }
                .onChange(of: environment.navigation.scrollToTopToken(for: .settings)) { _, _ in
                    withAnimation(AppMotion.fold) { scrollPosition.scrollTo(edge: .top) }
                }
        }
        .background(Color.groundPage)
        .readableContentWidth()
        .navigationTitle("Settings")
        .sheet(isPresented: $confirmsDelete) {
            DeleteAccountSheet(login: connection.config?.account?.login) {
                try await environment.deleteAccount()
            }
        }
    }

    private var settingsScroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.sm) {
                if let endSample {
                    samplesBlock(endSample)
                } else if connection.isHosted {
                    accountBlocks
                } else if connection.isPaired {
                    // Before a way in is chosen, which only the Mac's Settings window can show, neither.
                    workerBlocks
                }
                HandednessSection()
                QuickLabelsSection()
                TicketWarningLabelsSection()
                DiffFontSection()
                    .recordsDiffFontChanges(environment.usage)
                #if os(iOS)
                    if !environment.isSample {
                        askReminderSection
                    }
                #endif
                UsageSharingSection(usage: environment.usage, config: environment.isSample ? nil : connection.config)
                PRPageBlock("About") {
                    PRValueLine("Version", value: AppIdentity.appVersion())
                }
            }
            .padding(.bottom, Space.xl)
            .animation(AppMotion.fold, value: connection.config)
            .animation(AppMotion.fold, value: environment.alertPermission.status)
        }
        .scrollDismissesKeyboard(.interactively)
        .accessibilityIdentifier("prhub-settings")
    }

    private func samplesBlock(_ endSample: @escaping () -> Void) -> some View {
        PRPageBlock(
            "Sample PRs",
            note: connection.build.signInWithGitHub
                ? "Sign in with GitHub to see your own PRs."
                : "PRHub shows your own PRs through a pr-worker that you deploy to your Cloudflare account. "
                + "The guide is at github.com/jai/prhub."
        ) {
            Text("You're looking at sample PRs in made-up repos. Nothing you do here reaches GitHub.")
                .font(.appFootnote)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("prhub-samples-explained")
            Button(
                connection.build.signInWithGitHub ? "Sign in with GitHub" : "Connect your own Worker",
                systemImage: (connection.build.signInWithGitHub ? AppIcon.signIn : AppIcon.ownWorker).symbol
            ) { endSample() }
                .buttonStyle(PRButtonStyle(.primary))
                .disabled(signIn?.isWorking == true)
                .accessibilityIdentifier("prhub-connect-own-worker")
            if let problem = signIn?.signInProblem {
                ProblemLine(message: problem)
                    .accessibilityIdentifier("prhub-samples-sign-in-problem")
            }
        }
    }

    // MARK: - Signed in with GitHub

    /// GitHub's install and installation pages open in the browser as usual; coming back reads the config fresh.
    private var leavingForGitHub: OpenURLAction {
        OpenURLAction { [connection, openURL] url in
            connection.leavesForGitHub(url)
            openURL(url)
            return .handled
        }
    }

    @ViewBuilder private var accountBlocks: some View {
        let account = connection.config?.account
        PRPageBlock("GitHub") {
            PRValueLine("Signed in as", value: account?.login ?? connection.config?.login ?? "…")
                .accessibilityIdentifier("prhub-account-login")
            if let config = connection.config, config.isOn(.push), AppIdentity.receivesPushes {
                reviewAlertsLine
            }
        }
        GitHubAccessBlock(
            appName: "PRHub",
            installations: connection.config?.installations ?? [],
            installURL: PRHubBuild.appInstallURL,
            isChecking: connection.isCheckingInstallations,
            onRefresh: { await connection.refreshInstallations() }
        )
        .environment(\.openURL, leavingForGitHub)
        .task(id: connection.config?.account?.login) {
            if connection.config?.installations == nil {
                await connection.refreshInstallations()
            }
        }
        AccountKeySection(provider: .anthropic, connection: connection)
            .id(PRHubSettingsSection.ai)
        AccountKeySection(provider: .linear, connection: connection)
            .id(PRHubSettingsSection.linear)
        PRPageBlock(
            "Account",
            note: "Sign out forgets your PRs on this \(AppIdentity.deviceName). Delete account also deletes everything "
                + "PRHub keeps for you and removes its access on GitHub."
        ) {
            Button("Sign out", systemImage: AppIcon.signOut.symbol) {
                signingOut = true
                Task {
                    await environment.signOut()
                    signingOut = false
                }
            }
            .buttonStyle(PRButtonStyle(.neutral))
            .disabled(signingOut)
            .accessibilityIdentifier("prhub-sign-out")
            Button("Delete account", systemImage: AppIcon.delete.symbol, role: .destructive) {
                confirmsDelete = true
            }
            .buttonStyle(PRButtonStyle(.tinted))
            .tint(Color.toneBad)
            .accessibilityIdentifier("prhub-delete-account")
        }
    }

    @ViewBuilder private var workerBlocks: some View {
        PRPageBlock("pr-worker") {
            PRValueLine("Worker", value: connection.host ?? "Not connected")
                .accessibilityIdentifier("prhub-worker-host")
            PRValueLine("GitHub login", value: connection.config?.login ?? "Not read yet")
            if let config = connection.config {
                PRValueLine("Push", value: config.isOn(.push) ? "On" : "Off: syncs when opened")
                PRValueLine(
                    "Updates", value: config.isOn(.webhooks) ? "Within seconds (webhooks)" : "About once a minute"
                )
                PRValueLine("AI", value: config.aiWords)
                    .accessibilityIdentifier("prhub-ai-features")
                if config.isOn(.push), AppIdentity.receivesPushes {
                    reviewAlertsLine
                }
            }
        }
        PRPageBlock {
            Button("Disconnect from this pr-worker", role: .destructive) { confirmsDisconnect = true }
                .buttonStyle(PRButtonStyle(.tinted))
                .tint(Color.toneBad)
                .accessibilityIdentifier("disconnectWorker")
                .confirmationDialog(
                    "Disconnect from \(connection.host ?? "this pr-worker")?",
                    isPresented: $confirmsDisconnect, titleVisibility: .visible
                ) {
                    Button("Disconnect", role: .destructive) { Task { await environment.disconnect() } }
                } message: {
                    Text("PRHub forgets this Worker and its PRs. To connect again, run npm run pair on your "
                        + "pr-worker for a new setup link.")
                }
        }
        .padding(.top, Space.lg)
    }

    /// Whether a review request shows as a notification, and the way to turn that on.
    @ViewBuilder private var reviewAlertsLine: some View {
        let permission = environment.alertPermission
        switch permission.status {
        case .allowed:
            PRValueLine("Review alerts", value: "On")
        case .notAsked:
            Button("Turn on review alerts", systemImage: AppIcon.alertsTurnOn.symbol) {
                Task { await permission.ask() }
            }
            .buttonStyle(PRButtonStyle(.neutral))
            .accessibilityIdentifier("prhub-turn-on-alerts")
        case .denied:
            #if os(iOS)
                Button("Review alerts are off in iOS Settings", systemImage: AppIcon.alertsOff.symbol) {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(PRButtonStyle(.neutral))
            #else
                PRValueLine("Review alerts", value: "Off in System Settings")
            #endif
        case .unknown:
            PRValueLine("Review alerts", value: "…")
                .task { await permission.reload() }
        }
    }

    #if os(iOS)
        private var askReminderSection: some View {
            let reminder = environment.askReminders
            let permission = environment.alertPermission
            return PRPageBlock(
                "Notifications", note: "Get one reminder to return to a PR after asking AI. A new delay applies to your next Ask."
            ) {
                PRValueLine("Ask reminder") {
                    Picker("Ask reminder", selection: Binding(get: { reminder.delay }, set: { reminder.setDelay($0) })) {
                        ForEach(PRHubAskReminders.Delay.allCases, id: \.self) { delay in
                            Text(delay == .off ? "Off" : "\(delay.rawValue) minutes").tag(delay)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                }
                .accessibilityIdentifier("prhub-ask-reminder-delay")
                if reminder.delay != .off {
                    switch permission.status {
                    case .notAsked:
                        Button("Turn on notifications", systemImage: AppIcon.alertsTurnOn.symbol) {
                            Task { await permission.ask() }
                        }
                        .buttonStyle(PRButtonStyle(.neutral))
                    case .denied:
                        Button("Notifications are off in iOS Settings", systemImage: AppIcon.alertsOff.symbol) {
                            if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                        .buttonStyle(PRButtonStyle(.neutral))
                    case .allowed, .unknown:
                        EmptyView()
                    }
                }
            }
            .task { await permission.reload() }
        }
    #endif
}
