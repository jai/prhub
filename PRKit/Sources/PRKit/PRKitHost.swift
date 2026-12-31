import DurableNetworking
import Foundation
import PRKitCore

/// An approval composer interaction or the outcome of its submission. Carries no user-entered text.
public enum PRApprovalStep: String, Encodable, Sendable {
    case open, submit, success, failure, dismiss
}

/// What the app PRKit is embedded in gives it. PRHub's is `PRHubPRHost` (app/PRHubCore/App/PRHubHost.swift).
@MainActor
public protocol PRKitHost: AnyObject, Sendable {
    /// Where every request goes and the bearer it carries. Read once, when the kit is made.
    var access: PRViewerAccess { get }
    /// Every request the PR screens make goes through it (DurableNetworking): PRKit never makes one of its own. In an
    /// app, `URLSessionTransport(isInForeground:)`, so a request made while the app is in front waits for a network and
    /// one from a background wake does not. Read once, when the kit is made.
    var transport: any HTTPTransport { get }
    /// What the Worker serves and where the org filter starts. Read each time a screen asks, so a new Worker config
    /// shows at once.
    var configuration: PRKitConfiguration { get }
    /// A queue that keeps a write until the Worker has it (`PRKitOutbox`); nil sends each write straight to the Worker.
    var outbox: (any PRKitOutbox)? { get }
    /// `production` or `sandbox`: the APNs environment `POST /device/register` names with the push token.
    var apnsEnvironment: String { get }
    /// Made-up PRs and no Worker: nothing then leaves the phone (`PRSampleSet`).
    var samples: PRSampleSet? { get }
    /// What a test or benchmark launch asks of the PRs tab; `.none` in a normal launch.
    var launchOptions: PRKitLaunchOptions { get }
    /// Everything PRKit tells the app, as it happens (`PRKitEvent`).
    func receive(_ event: PRKitEvent)
    /// Account-scoped diagnostics, separate from anonymous usage events.
    func recordApproval(_ step: PRApprovalStep, on ref: PullRequestRef)
    /// An Ask accepted for delivery, or review activity relevant to a host's follow-up reminder.
    func receiveReviewActivity(_ activity: PRKitReviewActivity)
    /// Whether the host has a reminder whose cancellation can be determined from this PR, or from a list refresh (nil).
    func needsReviewObservation(for ref: PullRequestRef?) -> Bool
    /// A PR's files that failed to download or be written: for the host's event log.
    func log(_ line: String)
    /// Where the PR mirror keeps its files (`PRMirrorLocation`): the app group's, so a Notification Service Extension
    /// can prefetch an alert's PR (`PRPushPrefetch`). Nil: the app's caches.
    var mirrorDirectory: URL? { get }
    /// The empty list's link (`PREmptyHint.link`) is about to open outside the app: the host can read its config again
    /// when the app comes back.
    func opensEmptyHintLink(_ url: URL)
}

public extension PRKitHost {
    func recordApproval(_: PRApprovalStep, on _: PullRequestRef) {}

    func receiveReviewActivity(_: PRKitReviewActivity) {}
    func needsReviewObservation(for _: PullRequestRef?) -> Bool {
        false
    }

    var mirrorDirectory: URL? {
        nil
    }

    func opensEmptyHintLink(_: URL) {}
}

/// The features the PR screens follow and the org filter's starting point. Agent Pager's is `everything`; PRHub's
/// follows its pr-worker's `GET /device/config` (docs/api.md).
public struct PRKitConfiguration: Equatable, Sendable {
    public enum Feature: Sendable {
        case askAI, keyLines, rewrite
        /// The Worker pushes: the push token goes to its `POST /device/register`.
        case push
    }

    public var features: Set<Feature>
    public var orgDefault: PROrgDefault
    /// The GitHub login the Worker acts as: who a sample PR's review is from. Nil where it is not known.
    public var login: String?
    /// What the PR list says once the Worker has synced and has no PRs; nil says nothing.
    public var emptyHint: PREmptyHint?
    /// What the panel's Key lines page says while key lines are off, and the link that turns them on; nil leaves the
    /// panel on Files alone.
    public var keyLinesHint: PREmptyHint?
    /// The models and reasoning levels the Worker allows for Ask AI (`ai.features.ask` of `GET /device/config`). Nil
    /// on older Workers or when Ask AI is off: no picker is shown and the Worker uses its default.
    public var askModels: PRAIFeatureModels?
    /// Why the host cannot serve Ask AI. The toolbar can open Ask to show the explanation.
    public var askSetupProblem: String?
    /// A person using their own key starts Key lines explicitly.
    public var keyLinesOnDemand: Bool
    /// Where the host lets someone add their Anthropic key. Nil shows the missing-key notice as text.
    public var aiSettingsURL: URL?

    public init(
        features: Set<Feature>, orgDefault: PROrgDefault, login: String? = nil, emptyHint: PREmptyHint? = nil,
        keyLinesHint: PREmptyHint? = nil, askModels: PRAIFeatureModels? = nil, aiSettingsURL: URL? = nil,
        askSetupProblem: String? = nil, keyLinesOnDemand: Bool = false
    ) {
        self.features = features
        self.orgDefault = orgDefault
        self.login = login
        self.emptyHint = emptyHint
        self.keyLinesHint = keyLinesHint
        self.askModels = askModels
        self.aiSettingsURL = aiSettingsURL
        self.askSetupProblem = askSetupProblem
        self.keyLinesOnDemand = keyLinesOnDemand
    }

    /// Every feature, and every owner in the list until someone picks a filter.
    public static let everything = PRKitConfiguration(
        features: [.askAI, .keyLines, .rewrite, .push], orgDefault: .everyOwner
    )

    public func isOn(_ feature: Feature) -> Bool {
        features.contains(feature)
    }
}

/// The host's words for something PRKit can't show yet, and a link that may fix it: PRHub's hosted service points an
/// empty list at installing its GitHub App, and key lines at the person's Anthropic key.
public struct PREmptyHint: Equatable, Sendable {
    public var title: String
    public var message: String
    public var linkTitle: String
    public var link: URL
    /// The host is asking whether the words still hold: a spinner shows in place of the link.
    public var isChecking: Bool

    public init(title: String, message: String, linkTitle: String, link: URL, isChecking: Bool = false) {
        self.title = title
        self.message = message
        self.linkTitle = linkTitle
        self.link = link
        self.isChecking = isChecking
    }
}

/// What a host's outbox keeps on the phone until the Worker has it: each kind its own job, with its own answer and
/// its own words when it is refused. Delivery is shared; meaning is not.
public enum PROutboxJob: Sendable {
    /// A PR write, posted to GitHub as the user.
    case write(PRWrite, ref: PullRequestRef)
    /// A question to the PR's AI. GitHub never sees it.
    case question(PRAskQuestion, ref: PullRequestRef)

    public enum Kind: Sendable {
        case write, question

        /// A refusal after the screen has gone, for a job the phone no longer knows more of (the app was restarted).
        func refusal(reason: String) -> String {
            switch self {
            case .write: "GitHub refused a write: \(reason)"
            case .question: "A question to a PR's AI couldn't be sent: \(reason)"
            }
        }
    }

    public var kind: Kind {
        switch self {
        case .write: .write
        case .question: .question
        }
    }

    public var ref: PullRequestRef {
        switch self {
        case let .write(_, ref), let .question(_, ref): ref
        }
    }
}

/// Where a job goes when the host keeps it on the phone until the Worker has it (Agent Pager's `WriteOutbox`).
/// `enqueue` answers with the item's id; the host hands the Worker's answer or refusal back to
/// `PRKitController.outboxAnswered` or `outboxRefused` under that id, with the job's kind.
@MainActor
public protocol PRKitOutbox: AnyObject {
    func enqueue(_ job: PROutboxJob) async throws -> String
    /// Whether a job of this kind for this PR is still on the phone.
    func isQueued(_ kind: PROutboxJob.Kind, about ref: PullRequestRef) -> Bool
    /// Stops the job `id` and forgets it. True only when nothing of it can have reached the Worker: it had not been
    /// tried yet. A pending comment changed or deleted before its add went is stopped this way, and sent again as it
    /// now reads.
    func cancel(_ id: String) async -> Bool
    /// Whether the job `id`, a write to this PR, is still on the phone, or may be: a pending comment whose job is on
    /// no phone and not on GitHub is sent again.
    func holds(job id: String, about ref: PullRequestRef) -> Bool
    /// Abandons any in-flight attempt stuck on a pre-suspend connection and retries queued jobs immediately.
    func kick() async
}

public extension PRKitOutbox {
    /// A host that can't stop a job: the change then follows the job once it has landed.
    func cancel(_: String) async -> Bool {
        false
    }

    /// A host that can't tell one job from another answers for the PR's writes as a whole.
    func holds(job _: String, about ref: PullRequestRef) -> Bool {
        isQueued(.write, about: ref)
    }

    /// A host whose outbox does not expose a manual kick ignores the nudge.
    func kick() async {}
}

/// What a UI test or a benchmark launch asks the PRs tab to do once it is showing.
public struct PRKitLaunchOptions: Sendable {
    /// The row, by `owner/repo#N`, to open three seconds after the tab shows.
    public var benchmarkRow: String?
    /// A link to show two seconds after that, as a notification would.
    public var linkAfterOpening: PullRequestRef?

    public init(benchmarkRow: String? = nil, linkAfterOpening: PullRequestRef? = nil) {
        self.benchmarkRow = benchmarkRow
        self.linkAfterOpening = linkAfterOpening
    }

    public static let none = PRKitLaunchOptions()

    var isEmpty: Bool {
        benchmarkRow == nil && linkAfterOpening == nil
    }
}

/// What PRKit tells its host (`PRKitHost.receive`).
public enum PRKitEvent: Equatable, Sendable {
    /// A PR's screen was made: from a tap, a link or `PRKitController.open`.
    case opened(PullRequestRef)
    /// A sync with the Worker ended.
    case synced(PRSyncTrigger, PRSyncOutcome)
    /// How many PRs ask for the user's review now, the ones swiped away left out: for a badge.
    case reviewRequests(Int)
    /// GitHub refused a write after its screen had gone. The PRs tab shows these words until they are dismissed.
    case writeRefused(String)
    /// A question to a PR's AI couldn't be sent after its sheet had gone. The PRs tab shows these words too.
    case questionRefused(String)
    /// A PR's content is on screen: how it was opened, whether the phone had it, and how long it took.
    case contentShown(PROpenReport)
    /// A request to the Worker failed: what it was for, and its status or why there was none. Each area's kind of
    /// failure at most once a minute (`PRViewerClient.reporting`).
    case requestFailed(PRRequestArea, PRRequestFailure)
    /// A pull to refresh began, on the PR list with how many rows it had, or on a PR's page (issue #55).
    case listRefreshStarted(rows: Int, screen: PRRefreshScreen)
    /// That refresh ended: how, how long it took, and the rows before and after.
    case listRefreshFinished(PRListRefreshFinish)
    /// Two seconds after a refresh ended the list was not back at rest: its geometry and state then.
    case listRefreshStuck(PRListRefreshStuck)
    /// The app left the foreground while a refresh ran, this long after it began.
    case listRefreshBackgrounded(milliseconds: Int, screen: PRRefreshScreen)
    /// A write of the user's (a review, a comment, a merge, an edit…): what it does, and whether GitHub took it, it
    /// is saved on the phone and still going, or why it failed. A refusal after its screen has gone is `writeRefused`.
    case wrote(PRWriteKind, PRActionOutcome)
    /// The Worker's model answered, or failed to: which answer, how it went and how long it took from the ask. For
    /// key lines, whether the PR's description reads as AI slop (the AI trash chip); nil when the answer doesn't say.
    case aiAnswered(PRAIKind, PRActionOutcome, milliseconds: Int, slop: Bool?)
    /// A question to the PR's AI: what asked it (typed, Explain, the description's Explain this PR, Retry) and whether
    /// the Worker has it, the phone saved it to send later, or why it failed. Never its words.
    case askSent(PRAskOrigin, PRActionOutcome)
    /// The Worker had a question but its agent gave no answer: it could not be handed on, or the turn failed. Once for
    /// each such question.
    case askAnswerFailed
    /// A review the AI drafted, used: added to the user's drafts, or posted with "go" or its Post button.
    case askReviewUsed(PRAskReviewUse)
    /// A Linear comment the AI proposed, posted on the user's yes, or why not (`refused`: Linear's own refusal).
    case askLinearPosted(PRActionOutcome)
}

/// One PR opened, from the tap to its content on screen (`PRKitEvent.contentShown`).
public struct PROpenReport: Equatable, Sendable {
    /// What opened it.
    public enum Source: String, CaseIterable, Sendable {
        /// A tapped alert.
        case push
        /// A row of the list.
        case list
        /// A PR link in the app, or one handed to `PRKitController.open`.
        case link
    }

    /// What the phone had when it opened.
    public enum Cache: String, CaseIterable, Sendable {
        /// The PR as it is now: shown at once.
        case hit
        /// An older copy: shown at once, then replaced by the new one.
        case stale
        /// Nothing: read from the Worker while the screen waited.
        case miss
    }

    public let source: Source
    public let cache: Cache
    /// From the tap to content on screen.
    public let timeToContentMilliseconds: Int
    /// Of that, waiting on the Worker: zero when the phone had it.
    public let networkMilliseconds: Int
    /// Of that, reading what arrived or what was on the phone into the screen's content.
    public let decodeMilliseconds: Int

    public init(
        source: Source, cache: Cache, timeToContentMilliseconds: Int, networkMilliseconds: Int, decodeMilliseconds: Int
    ) {
        self.source = source
        self.cache = cache
        self.timeToContentMilliseconds = timeToContentMilliseconds
        self.networkMilliseconds = networkMilliseconds
        self.decodeMilliseconds = decodeMilliseconds
    }
}
