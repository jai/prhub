import Foundation
import Observation
import PRKitCore
import SwiftUI

/// The PRs tab's one object, made once by the host at launch and kept: a silent push syncs PRs with no scene on
/// screen. Messages in are its methods; messages out go to `PRKitHost.receive`.
@MainActor
@Observable
public final class PRKitController {
    let model: PRsModel
    let navigation = PRNavigation()
    @ObservationIgnored let launchOptions: PRKitLaunchOptions

    /// A supplied network is controlled by its owner; otherwise the system path is watched.
    /// Drafts remain in Application Support unless an explicit directory is supplied.
    public convenience init(
        host: some PRKitHost, defaults: UserDefaults = .standard, network: PRNetwork? = nil, draftDirectory: URL? = nil
    ) {
        let storage = PRKitStorage.onDisk(
            directory: host.mirrorDirectory ?? PRKitStorage.defaultDirectory(samples: host.samples),
            draftDirectory: draftDirectory, defaults: defaults
        )
        self.init(host: host, storage: storage, network: network)
    }

    /// The kit over `storage`: on disk from the host's folders above; in memory in a unit test.
    public init(host: some PRKitHost, storage: PRKitStorage, network: PRNetwork? = nil) {
        let client = PRViewerClient(access: host.access, transport: host.transport)
            .reporting { area, failure in Task { @MainActor in host.receive(.requestFailed(area, failure)) } }
        model = PRsModel(client: client, samples: host.samples, storage: storage, network: network ?? PRNetwork())
        launchOptions = host.launchOptions
        model.outboxSource = { host.outbox }
        model.apnsEnvironment = host.apnsEnvironment
        model.featureSource = { host.configuration }
        model.onEvent = { host.receive($0) }
        model.recordApproval = { host.recordApproval($0, on: $1) }
        model.onReviewActivity = { host.receiveReviewActivity($0) }
        model.needsReviewObservation = { host.needsReviewObservation(for: $0) }
        model.onEmptyHintLink = { host.opensEmptyHintLink($0) }
        model.logFailures { line in Task { @MainActor in host.log(line) } }
        if network == nil {
            model.network.watch()
        }
    }

    /// For a test: a model made by hand.
    init(model: PRsModel) {
        self.model = model
        launchOptions = .none
    }

    /// How long a screen waits for GitHub's answer before a write carries on without it (15 seconds).
    public var answerWait: Duration {
        get { model.answerWait }
        set { model.answerWait = newValue }
    }

    /// Whether the device has a network now: what `prKitOfflineBanner` shows.
    public var network: PRNetwork {
        model.network
    }

    /// Where a host keeps the last good answers of its own reads over `client` (FeatureKit's `keptIn`): beside the PR
    /// screens' own, so the mirror's prune spares them and Disconnect clears them with the rest. Nil when the screens
    /// keep nothing on disk.
    public var keptFolder: URL? {
        model.keptFolder
    }

    /// The pr-worker client the PR screens use, for whatever else of the host talks to the same Worker.
    public var client: PRViewerClient {
        model.client
    }

    /// A wake or a foreground: brings the list up to date. One that finds a sync running waits for it.
    @discardableResult
    public func refresh(_ trigger: PRSyncTrigger) async -> PRSyncOutcome {
        await model.refresh(trigger)
    }

    /// The latest published review/comment by this viewer for the requested PRs in a refreshed list.
    /// Only those PRs' local detail files are decoded, alongside the list's viewer-specific review timestamp.
    public func latestReviewActivity(
        for refs: [PullRequestRef], in refreshed: [PullRequestRow], includeDetails: Bool = true
    ) async -> [PullRequestRef: Date] {
        await model.latestReviewActivity(for: refs, in: refreshed, includeDetails: includeDetails)
    }

    /// At each wake, the rows of the alerts still in Notification Center (`PRPush.row(in:)` of each), newest first: a
    /// tap on any of them opens its PR from the phone. One the Notification Service Extension missed is fetched now,
    /// and each one's files are kept while the alert stays. Ends by `deadline`.
    public func keepAlerts(_ rows: [PullRequestRow], deadline: Duration = .seconds(20)) async {
        await model.keepAlerts(rows, deadline: deadline)
    }

    /// The push token, kept for this launch; it goes to a Worker that pushes, now and at each foreground sync.
    public func register(apnsToken: String) {
        model.register(apnsToken: apnsToken)
    }

    /// After a pairing, or a config that turned push on: the token this launch already has.
    public func registerKnownToken() {
        model.registerKnownToken()
    }

    /// Shows this PR on the PRs tab, over nothing else. The host selects the tab.
    public func open(_ ref: PullRequestRef) {
        open(PRLink(ref: ref))
    }

    /// Shows this PR on the PRs tab, over nothing else, with its diff on top when the link asks for it (GitHub's
    /// `/files`): Back from the diff is the PR. The host selects the tab.
    public func open(_ link: PRLink) {
        navigation.pending = PRPendingOpen(link: link, source: .link, pushed: nil)
    }

    /// A tapped alert's PR (`PRPush`), over nothing else on the PRs tab. `row` is the row the alert carried
    /// (`PRPush.row(in:)`): the PR shows from the phone when its files are here, and is read at that version when not.
    public func open(alert ref: PullRequestRef, row: PullRequestRow?) {
        navigation.pending = PRPendingOpen(link: PRLink(ref: ref), source: .push, pushed: row)
    }

    /// Shows the PR that `text` names — a github.com PR link or `owner/repo#N` (`PRLinkParser`) — and says whether
    /// it named one. The way in for a link, and later for the clipboard, a share sheet or a quick jump.
    @discardableResult
    public func open(text: String) -> Bool {
        guard let link = PRLinkParser.link(in: text) else {
            return false
        }
        open(link)
        return true
    }

    /// Resolves the live `PRSession` for a standalone Ask AI window: reuses an active popped-out session or an open
    /// route session for `ref`, or creates one for window restoration.
    func askSession(for ref: PullRequestRef) -> PRSession {
        if let active = model.askWindowSession(for: ref) {
            return active
        }
        if let routeSession = navigation.routes.last(where: {
            $0.session.ref.normalizedAskKey == ref.normalizedAskKey
        })?.session {
            return routeSession
        }
        return model.session(for: ref, source: .link)
    }

    /// How many screens are pushed over the list: a PR, and its diff over it.
    public var openCount: Int {
        navigation.routes.count
    }

    /// Back to the list (or the selected PR's root on a permanent side-by-side split): the tab picked again while it
    /// shows. When already at root, scrolls the PR list to the top.
    public func popToRoot() {
        navigation.popToRoot()
    }

    /// The next PR ref after the currently shown PR description screen, or `nil` when at the list, on a diff, or on
    /// the last PR in the queue.
    var nextPullRequestOnScreen: PullRequestRef? {
        guard case let .pullRequest(session) = navigation.routes.last else {
            return nil
        }
        return navigation.nextPR(after: session.ref, fallbackRows: model.rows)
    }

    /// Replaces the currently shown PR description screen with the next PR in the active queue so Back still returns
    /// to the list. Returns `false` when not on a PR description screen or already on the last PR in the queue.
    @discardableResult
    func openNextPullRequestOnScreen() -> Bool {
        guard let nextRef = nextPullRequestOnScreen else {
            return false
        }
        let nextSession = model.session(for: nextRef, source: .list)
        navigation.routes = PRRoute.opening(nextSession, showsDiff: false)
        return true
    }

    /// PRHub's Disconnect: the rows, the mirror's files, the answers and the filter, so another Worker's PRs start
    /// from nothing.
    public func forgetEverything() {
        model.forgetEverything()
    }

    /// GitHub's answer to an outbox item (`PRKitOutbox`).
    public func outboxAnswered(id: String, data: Data) {
        model.outboxAnswered(id: id, data: data)
    }

    /// The Worker's refusal of an outbox item, in its own words, with what kind of job it was.
    public func outboxRefused(id: String, kind: PROutboxJob.Kind, reason: String) {
        model.outboxRefused(id: id, kind: kind, reason: reason)
    }
}

/// A PR to show on the PRs tab, and how it was asked for.
struct PRPendingOpen: Equatable {
    let link: PRLink
    let source: PROpenReport.Source
    /// The row an alert carried.
    let pushed: PullRequestRow?
}

/// What the PRs tab has open. Held by the controller, so nothing a tab does to its view can drop an open PR, and the same
/// screens show whichever way the tab is laid out: on a narrow screen a stack over the list; on a wide one the first PR
/// beside the list, with the rest stacked over it.
@MainActor
@Observable
final class PRNavigation {
    /// Stored before SwiftUI is told, where `@Observable` tells it first: SwiftUI can redraw while it is being told, read
    /// the screens from before the change and not be told again, so a review sent from an iPad's diff left its PR up with
    /// the list hidden (release run 45118718185, 2026-11-23).
    var routes: [PRRoute] {
        get {
            access(keyPath: \.routes)
            return screens
        }
        set {
            guard newValue != screens else {
                return
            }
            screens = newValue
            withMutation(keyPath: \.routes) {}
        }
    }

    @ObservationIgnored private var screens: [PRRoute] = []
    /// Ordered PR refs currently visible in the PR Queue, used by Next PR triage and preserved across fold/unfold.
    var queueRefs: [PullRequestRef] = []
    /// Scroll offset in the PR Queue list, preserved across compact/regular fold transitions without driving redraws.
    @ObservationIgnored var listScrollOffsetY: CGFloat = 0
    /// Incremented when the PRs tab is re-selected while already at its root, asking `PRsList` to scroll to top.
    var scrollToTopToken = 0
    /// Incremented on every PRs tab re-selection so `PRsSplitView` can close an overlay queue or restore a hidden sidebar.
    var reselectionToken = 0
    /// Whether `PRsView` is currently showing a permanent side-by-side Queue + Detail split (`unfoldedLandscape`).
    /// Kept in sync by `PRsView` and `PRsSplitView` so `popToRoot()` preserves the selected PR in permanent split
    /// (clearing only `detailRoutes`) and returns to the full-width PR list in compact or overlay-queue layouts.
    @ObservationIgnored var keepsPermanentSplit = false
    /// A PR opened from a link or an alert anywhere in the app: the PRs tab shows it, then sets this back to `nil`.
    var pending: PRPendingOpen?
    /// The live chat's bar was tapped: its PR opens with the Ask sheet over it (`openAskActivity`).
    var opensAskOnArrival: PullRequestRef?
    #if os(macOS)
        /// What `macPath` last took off the stack, nearest first: a `TabStack` coming back to the tab empties the path,
        /// then sets what it had open again.
        private var popped: [PRRoute] = []

        /// `routes` as the Mac's stack binds them. A Mac window's tabs share one navigation column, and SwiftUI traps
        /// (`AnyNavigationPath.Error.comparisonTypeMismatch`) when a tab binds a path of another type than the tab before
        /// it, so the PRs tab binds a `NavigationPath`, as a host's tabs do. Its screens are pushed by `routes`; SwiftUI
        /// only takes them off (Back), and `TabStack` puts them back.
        var macPath: NavigationPath {
            get { NavigationPath(routes) }
            set {
                if newValue.count <= routes.count {
                    popped = Array((routes.dropFirst(newValue.count) + popped).prefix(Self.poppedLimit))
                    routes = Array(routes.prefix(newValue.count))
                } else {
                    let restored = popped.prefix(newValue.count - routes.count)
                    routes += restored
                    popped.removeFirst(restored.count)
                }
            }
        }

        private static let poppedLimit = 20
    #endif

    /// The PR beside the list on a wide screen.
    var selected: PRSession? {
        guard case let .pullRequest(session) = routes.first else {
            return nil
        }
        return session
    }

    /// What is stacked over that PR: its diff, and any PR a link in it opened.
    var detailRoutes: [PRRoute] {
        get { Array(routes.dropFirst()) }
        set { routes = Array(routes.prefix(1)) + newValue }
    }

    /// The diff on show, if one is: on a wide screen it takes the list's room, and the keyboard steps through it.
    var diffOnShow: PRSession? {
        guard case let .diff(session) = routes.last else {
            return nil
        }
        return session
    }

    var showsDiff: Bool {
        diffOnShow != nil
    }

    /// Returns the PRs tab to its root:
    /// - Compact and non-permanent-split layouts: clears `routes` back to the full-width PR list.
    /// - Permanent side-by-side splits: clears pushed `detailRoutes` back to the selected PR's root without blanking
    ///   the detail pane.
    /// When already at root, requests the PR list to scroll to the top.
    /// Returns `true` when routes were popped, `false` when already at root.
    @discardableResult
    func popToRoot() -> Bool {
        reselectionToken &+= 1
        if keepsPermanentSplit {
            guard !detailRoutes.isEmpty else {
                scrollToTopToken &+= 1
                return false
            }
            detailRoutes = []
            return true
        }
        guard !routes.isEmpty else {
            scrollToTopToken &+= 1
            return false
        }
        routes = []
        return true
    }

    /// The next PR after `ref` in the active queue (falling back to `fallbackRows` when opened before the list painted).
    func nextPR(after ref: PullRequestRef, fallbackRows: [PullRequestRow] = []) -> PullRequestRef? {
        adjacentPR(from: ref, offset: 1, fallbackRows: fallbackRows)
    }

    /// The previous PR before `ref` in the active queue.
    func previousPR(before ref: PullRequestRef, fallbackRows: [PullRequestRow] = []) -> PullRequestRef? {
        adjacentPR(from: ref, offset: -1, fallbackRows: fallbackRows)
    }

    private func adjacentPR(
        from ref: PullRequestRef,
        offset: Int,
        fallbackRows: [PullRequestRow]
    ) -> PullRequestRef? {
        let ordered = queueRefs.isEmpty
            ? fallbackRows.map { PullRequestRef(repo: $0.repo, number: $0.number) }
            : queueRefs
        guard let index = ordered.firstIndex(of: ref) else {
            return ordered.first { $0 != ref }
        }
        let target = index + offset
        guard ordered.indices.contains(target) else {
            return nil
        }
        return ordered[target]
    }
}

/// The PRs tab: the host puts it in a tab of its own.
public struct PRKitRoot: View {
    let kit: PRKitController
    @AppStorage(handednessIn: nil) private var handedness
    #if os(macOS)
        @Environment(\.openAskWindow) private var openAskWindow
    #endif

    public init(_ kit: PRKitController) {
        self.kit = kit
    }

    public var body: some View {
        PRsView(model: kit.model, navigation: kit.navigation, launchOptions: kit.launchOptions)
            .environment(kit.model)
            .environment(\.handedness, handedness)
            .observingDuoVerticalToolbarEdge()
            .chatTheme(.prHub)
        #if os(macOS)
            .onAppear { kit.model.onOpenAskWindow = openAskWindow?.open }
        #endif
    }
}

public extension View {
    /// On the host's root, over every tab: a PR link on any of them can then open the PR there
    /// (`opensPullRequestLinks`).
    func prKitEnvironment(_ kit: PRKitController) -> some View {
        environment(kit.model)
            .chatTheme(.prHub)
    }

    /// On a `NavigationStack`: PR links in it push the PR on this stack (the phone); elsewhere they open as links. A
    /// link to a PR's files pushes its diff over it, and a PR row's Review shortcut does the same.
    func opensPullRequestLinks(in path: Binding<NavigationPath>, backGoesToRoot: Bool = false) -> some View {
        opensPullRequestLinks(on: .path(path, backGoesToRoot: backGoesToRoot))
    }

    /// Inside that stack: where those PRs and their diffs land.
    func showsPullRequests() -> some View {
        modifier(PullRequestDestination())
    }
}
