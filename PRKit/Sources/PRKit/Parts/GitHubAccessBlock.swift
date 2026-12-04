import PRKitCore
import PRKitDesign
import SwiftUI

/// Where a GitHub App reaches for the person: each account it is installed on, opening that installation's settings on
/// GitHub, a way to re-scan GitHub access, and a link to install or manage org installations. Settings' "GitHub access"
/// block (DESIGN.md, Page and block).
public struct GitHubAccessBlock: View {
    let appName: String
    let installations: [GitHubInstallation]
    let installURL: URL
    let isChecking: Bool
    let onRefresh: (@MainActor @Sendable () async -> Void)?

    /// `appName` names the App in the block's words ("PRHub"); `installURL` is its `installations/new` page.
    /// `isChecking` while the host reads the installations again, back from GitHub or on manual refresh.
    public init(
        appName: String,
        installations: [GitHubInstallation],
        installURL: URL,
        isChecking: Bool = false,
        onRefresh: (@MainActor @Sendable () async -> Void)? = nil
    ) {
        self.appName = appName
        self.installations = installations
        self.installURL = installURL
        self.isChecking = isChecking
        self.onRefresh = onRefresh
    }

    private var note: String {
        if installations.isEmpty {
            "\(appName) sees pull requests only where its GitHub App is installed. An org owner installs it; a "
                + "member can ask for it on the same page."
        } else {
            "\(appName) sees pull requests where its GitHub App is installed. Tap a connected account to manage its "
                + "repositories on GitHub."
        }
    }

    private var installButtonTitle: String {
        installations.isEmpty ? "Install \(appName) App on your orgs" : "Manage or install on more orgs"
    }

    public var body: some View {
        PRPageBlock("GitHub access", note: note) {
            if isChecking {
                HStack(spacing: Space.sm) {
                    ProgressView()
                    Text("Checking GitHub…")
                        .font(.appFootnote)
                        .foregroundStyle(Color.inkQuiet)
                }
                .transition(.fold)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("github-access-checking")
            } else if installations.isEmpty {
                Text("\(appName) isn't installed on any of your accounts yet.")
                    .font(.appFootnote)
                    .foregroundStyle(Color.inkQuiet)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.fold)
                    .accessibilityIdentifier("github-access-none")
            }
            ForEach(installations) { installation in
                GitHubInstallationLine(installation)
                    .transition(.fold)
            }
            actionsRow
        }
        .animation(AppMotion.fold, value: installations)
        .animation(AppMotion.fold, value: isChecking)
    }

    @ViewBuilder private var actionsRow: some View {
        if let onRefresh {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.sm) {
                    installLink
                    Spacer(minLength: 0)
                    refreshButton(onRefresh)
                }
                VStack(alignment: .leading, spacing: Space.sm) {
                    installLink
                    refreshButton(onRefresh)
                }
            }
        } else {
            installLink
        }
    }

    private var installLink: some View {
        Link(destination: installURL) {
            Label(installButtonTitle, systemImage: AppIcon.installApp.symbol)
                .labelStyle(.iconText)
        }
        .buttonStyle(PRButtonStyle(.secondary))
        .accessibilityIdentifier("github-access-add-account")
    }

    private func refreshButton(_ action: @escaping @MainActor @Sendable () async -> Void) -> some View {
        Button {
            Task { await action() }
        } label: {
            Label("Refresh", systemImage: AppIcon.refresh.symbol)
                .labelStyle(.iconText)
        }
        .buttonStyle(PRButtonStyle(.secondary))
        .disabled(isChecking)
        .accessibilityIdentifier("github-access-refresh")
        .accessibilityLabel("Refresh GitHub access")
    }
}

/// One account the App is installed on: its picture and name, which repositories, and Connected or Suspended status.
/// The whole line opens the installation's settings on GitHub.
public struct GitHubInstallationLine: View {
    let installation: GitHubInstallation

    public init(_ installation: GitHubInstallation) {
        self.installation = installation
    }

    public var body: some View {
        Link(destination: installation.settingsURL) {
            HStack(alignment: .center, spacing: Space.md) {
                PRAvatar(author: .init(login: installation.account, avatarUrl: installation.avatarURL?.absoluteString))
                // Status sits at the right while it fits there, and under the words at a large text size.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: Space.md) {
                        words
                        Spacer(minLength: 0)
                        statusChip
                    }
                    VStack(alignment: .leading, spacing: Space.xs) {
                        words
                        statusChip
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Image(AppIcon.openExternally)
                    .font(.appCaption.weight(.semibold))
                    .foregroundStyle(Color.inkQuiet)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: PRStyle.controlHeight)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .animation(AppMotion.swap, value: installation)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(installation.spokenWords)
        .accessibilityHint("Opens its settings on GitHub")
        .accessibilityIdentifier("github-installation-\(installation.account)")
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: Space.xxs) {
            Text(installation.account)
                .font(.appFootnote.weight(.semibold))
                .foregroundStyle(Color.ink)
            Text(installation.repositoriesWords)
                .font(.appCaption)
                .foregroundStyle(Color.inkQuiet)
                .contentTransition(.opacity)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var statusChip: some View {
        if installation.suspended {
            StatusChip(text: "Suspended", tint: .toneBad)
                .fixedSize()
                .transition(.opacity)
        } else {
            StatusChip(text: "Connected", icon: .ok, tint: .toneGood)
                .fixedSize()
                .transition(.opacity)
        }
    }
}

extension GitHubInstallation {
    /// What VoiceOver says for its line: the account, which repositories, and Connected or Suspended.
    var spokenWords: String {
        [account, repositoriesWords, suspended ? "Suspended" : "Connected"].joined(separator: ", ")
    }
}
