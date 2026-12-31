import DurableNetworking
import Foundation

// Every file of the app reads PRKit's types (the PR screens, their models and the design parts) without its own import.
@_exported import PRKit

/// PRHub's side of the PR screens (`PRKitHost`): the pr-worker it paired with, the features that Worker's
/// `GET /device/config` serves, and its writes through `PRHubOutbox`.
@MainActor
final class PRHubPRHost: PRKitHost {
    private let connectionAccess: PRViewerAccess
    var access: PRViewerAccess {
        PRViewerAccess(
            baseURL: connectionAccess.baseURL, bearer: connectionAccess.bearer, discard: connectionAccess.discard,
            reviewDiagnostics: { [weak self] in await self?.diagnosticsAccount }
        )
    }

    private var diagnosticsAccount: String? {
        guard samples == nil, let config = config(), usage.sharesReviewDiagnostics(for: config) else { return nil }
        return config.reviewDiagnosticsAccount
    }

    let samples: PRSampleSet?
    let usage: UsageAnalytics
    /// The connection's config, read through: a new config shows at once. `nil` before the first read.
    var config: @MainActor () -> DeviceConfig? = { nil }
    /// Whether the connection is reading the installations again, back from GitHub (`WorkerConnection`).
    var isCheckingInstallations: @MainActor () -> Bool = { false }
    /// The empty list's link is opening on GitHub.
    var leavesForGitHub: @MainActor (URL) -> Void = { _ in }
    var reviewActivity: (@MainActor (PRKitReviewActivity) -> Void)?
    var reviewObservation: (@MainActor (PullRequestRef?) -> Bool)?

    init(access: PRViewerAccess, samples: PRSampleSet?, usage: UsageAnalytics) {
        connectionAccess = access
        self.samples = samples
        self.usage = usage
    }

    /// A test's stand-in Worker; set before the PR screens are made, which read it once.
    var transportOverride: (any HTTPTransport)?

    var transport: any HTTPTransport {
        transportOverride ?? AppNetwork.transport
    }

    var configuration: PRKitConfiguration {
        Self.configuration(config(), isCheckingInstallations: isCheckingInstallations())
    }

    func opensEmptyHintLink(_ url: URL) {
        leavesForGitHub(url)
    }

    /// What the PR screens follow of a Worker's config: its features, its `orgs` as the filter's default (else every
    /// owner), its login, and on the hosted Worker the empty list's pointer to where the GitHub App is missing (or
    /// Checking GitHub while the installations are read again). An explicit missing-key flag points to AI Settings.
    static func configuration(
        _ config: DeviceConfig?, isCheckingInstallations: Bool = false, locale: Locale = .current
    ) -> PRKitConfiguration {
        let all: [PRKitConfiguration.Feature: DeviceFeature] = [
            .askAI: .askAI, .keyLines: .keyLines, .rewrite: .rewrite, .push: .push,
        ]
        let needsAIKey = config.map { $0.hosted && $0.aiKeyRequired && !$0.isOn(.keyLines) } == true
        return PRKitConfiguration(
            features: Set(all.filter { config?.isOn($0.value) == true }.keys),
            orgDefault: .following(orgs: config?.orgs),
            login: config?.login,
            emptyHint: config.flatMap { config in
                guard config.hosted else {
                    return nil
                }
                return isCheckingInstallations ? checkingHint : installHint(config, locale: locale)
            },
            keyLinesHint: needsAIKey ? anthropicKeyHint : nil,
            askModels: config?.ai?.features.ask,
            aiSettingsURL: needsAIKey ? PRHubBuild.aiSettingsURL : nil,
            askSetupProblem: config?.askSetupProblem,
            keyLinesOnDemand: config?.hosted == true && config?.account?.anthropicKey == true
        )
    }

    /// Back from GitHub, while the hosted Worker reads where the App is installed: no link to GitHub yet.
    static let checkingHint = PREmptyHint(
        title: "Checking GitHub…",
        message: "PRHub is reading where its GitHub App is installed.",
        linkTitle: "Install PRHub App",
        link: PRHubBuild.appInstallURL,
        isChecking: true
    )

    /// The hosted Worker says this account needs its own Anthropic key to run Key lines.
    static let anthropicKeyHint = PREmptyHint(
        title: "Key lines need your Anthropic key",
        message: "PRHub reads each change with your own Anthropic key, billed to your Anthropic account. Add it in "
            + "Settings, under AI, and key lines show here.",
        linkTitle: "Add your key in Settings",
        link: PRHubBuild.settingsURL
    )

    /// The hosted Worker sees only repos where the PRHub App is installed, so an empty list says where it is and
    /// where it is missing: on no account, suspended, or not on the person's own.
    static func installHint(_ config: DeviceConfig, locale: Locale = .current) -> PREmptyHint {
        guard let installations = config.installations else {
            return genericInstallHint
        }
        let active = installations.filter { !$0.suspended }
        let suspended = installations.filter(\.suspended)
        if installations.isEmpty {
            return PREmptyHint(
                title: "PRHub isn't installed yet",
                message: "PRHub sees pull requests where its GitHub App is installed, and it isn't on any of your "
                    + "accounts yet. Install it on your own account or an org; an org owner installs it, a member can "
                    + "ask for it.",
                linkTitle: "Install PRHub App",
                link: PRHubBuild.appInstallURL
            )
        }
        if active.isEmpty, let first = suspended.first {
            return PREmptyHint(
                title: "PRHub is suspended",
                message: "The PRHub App is suspended on \(names(suspended, locale: locale)), so PRHub sees no pull requests there. An "
                    + "owner can unsuspend it in the installation's settings on GitHub.",
                linkTitle: "Open \(first.account) on GitHub",
                link: first.settingsURL
            )
        }
        let login = config.account?.login ?? config.login
        let ownMissing = login.flatMap { login in
            installations.contains { $0.accountType == .user && $0.account.lowercased() == login.lowercased() }
                ? nil : login
        }
        let missing = [
            ownMissing.map { "It isn't installed on your own account, \($0)." },
            suspended.isEmpty ? nil : "It's suspended on \(names(suspended, locale: locale)).",
        ].compactMap(\.self)
        let installed = "None of your pull requests or review requests are open in \(names(active, locale: locale)), where PRHub is "
            + "installed."
        return PREmptyHint(
            title: "No PRs yet",
            message: ([installed] + missing).joined(separator: " "),
            linkTitle: "Add another account",
            link: PRHubBuild.appInstallURL
        )
    }

    /// "acme", "acme and globex", "acme, globex, and initech".
    private static func names(_ installations: [GitHubInstallation], locale: Locale) -> String {
        installations.map(\.account).formatted(.list(type: .and).locale(locale))
    }

    /// Before the Worker has read where the App is installed.
    static let genericInstallHint = PREmptyHint(
        title: "No PRs yet",
        message: "PRHub sees pull requests in orgs and accounts where the PRHub GitHub App is installed. An org owner "
            + "installs it; a member can ask for it.",
        linkTitle: "Install PRHub App on your orgs",
        link: PRHubBuild.appInstallURL
    )

    /// `PRHubOutbox` for a paired or signed-in Worker; none for the samples.
    var outbox: (any PRKitOutbox)?
    var apnsEnvironment: String {
        APNSEnvironment.current()
    }

    var launchOptions: PRKitLaunchOptions {
        .none
    }

    func receive(_ event: PRKitEvent) {
        if let event = AnalyticsEvent(event) {
            usage.record(event)
        }
    }

    /// The hosted Worker identifies the session. Never put a PR reference into anonymous analytics.
    func recordApproval(_ step: PRApprovalStep, on ref: PullRequestRef) {
        guard diagnosticsAccount != nil else { return }
        let client = PRViewerClient(access: access, transport: transport)
        Task {
            // A diagnostic must never hold up the composer or trigger another review.
            try? await client.post("prs/\(ref.repo)/\(ref.number)/approval-event", step)
        }
    }

    func receiveReviewActivity(_ activity: PRKitReviewActivity) {
        reviewActivity?(activity)
    }

    func needsReviewObservation(for ref: PullRequestRef?) -> Bool {
        reviewObservation?(ref) == true
    }

    /// PRHub has no event log: the system log has it (`PRMirror`).
    func log(_: String) {}

    /// The app group's, which PRHubNotifications fills before an alert's tap. Samples keep their own.
    var mirrorDirectoryOverride: URL?

    var mirrorDirectory: URL? {
        mirrorDirectoryOverride ?? (samples == nil ? Self.mirrorDirectory() : nil)
    }

    /// The mirror in the app group (`PRHubAppGroup` in Info.plist), in its Application Support. `PRMirrorLocation`
    /// moves a mirror from an earlier build's caches there, so nothing is downloaded again.
    nonisolated static func mirrorDirectory(bundle: Bundle = .main) -> URL {
        // Empty on the Mac (PRHub.xcconfig), whose mirror stays in its own Application Support.
        let group = (bundle.object(forInfoDictionaryKey: "PRHubAppGroup") as? String).flatMap { $0.isEmpty ? nil : $0 }
        return PRMirrorLocation.directory(appGroup: group)
    }
}

extension PRViewerAccess {
    /// The paired pr-worker or the hosted Worker, with this phone's secret as the bearer. `refused` hears each `401`.
    static func paired(
        endpoint: WorkerEndpoint, secret: @escaping @Sendable () throws -> String,
        refused: @escaping @Sendable () async -> Void = {}
    ) -> PRViewerAccess {
        PRViewerAccess(baseURL: { endpoint.url }, bearer: { try secret() }, discard: refused)
    }
}

extension PRViewerClient {
    /// `DELETE /device/pair`: the Worker forgets this secret. `204`.
    func unpair() async throws {
        try await delete("device/pair")
    }
}
