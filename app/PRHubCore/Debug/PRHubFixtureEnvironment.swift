#if DEBUG
    import Foundation
    import PRKit
    import Synchronization
    #if os(iOS)
        import notify
        import UIKit
    #endif

    /// Debug builds only: the launch arguments the UI tests and the screenshot captures use to put PRHub on screen with no
    /// Worker. Tester Army's modes (e2e/e2e.config.ts) are the same ones.
    /// - `-PRHubFirstRun`: onboarding, as on a new phone, with a pairing that is always refused and a fake hosted Worker:
    ///   Sign in with GitHub signs in as `octocat` at once (`-PRHubSignInDenied`: GitHub says the person cancelled), and the
    ///   list is the samples. The ways in follow the build's flags; `-PRHubSelfHosted YES` (any flag, `PRHubBuild`) changes
    ///   one.
    /// - `-PRHubHosted`: signed in on that fake hosted Worker. With `-PRHubSignedOut` GitHub signed the person out; with
    ///   `-PRHubHostedEmpty` the list is empty; with `-PRHubSettings` it opens on
    ///   Settings. The App is installed on `octocat`, on two of acme's repos and, suspended, on initech; with
    ///   `-PRHubInstallations none` on no account, and with `-PRHubInstallations onReturn` on `octocat` alone until the
    ///   app leaves the foreground (as for GitHub), and on acme too when it comes back.
    ///   With `-PRHubAskSetupDenied`, saving a key enables Key lines and Rewrite while Ask shows why it is off.
    /// - `-PRHubPaired`: the PRs and Settings over the sample PRs as if paired, every AI feature on. With `-PRHubSettings`
    ///   it opens on Settings; with `-PRHubLongDiff` For review starts with a PR whose one file is longer than the screen,
    ///   for the diff's bars; with `-PRHubLongLines` it starts with a PR of lines too long for any screen
    ///   (`PRHubLongLineSamples`); with `-PRHubCompactWidth` the PRs tab lays out as in a narrow Split View; with
    ///   `PRHubReviewResponse` in the launch environment holds the review until the test posts that Darwin notification.
    ///   With `-PRHubSlowReview` a review takes 10 seconds to land, so a UI test still finds its toast after a navigation,
    ///   and its toast then stays, so the test reads what it says however slowly it looks;
    ///   with `-PRHubCountReviewSubmissions` the toast includes the fixture’s total number of submit calls;
    ///   with `-PRHubPendingAddRefused` a pending comment added on a line is refused, as GitHub refuses one on a line
    ///   outside the diff, so a UI test can show a failed one;
    ///   with `-PRHubReviewGeneration pending|failed`, the checkout PR has a pending or failed background AI review;
    ///   with `-PRHubHiddenLines` For review starts with a PR whose diff leaves lines out (`PRHubHiddenLineSamples`);
    ///   with `-PRHubFeedback` the Worker serves Feedback, over two sample chats that never leave the device
    ///   (`FeatureSamples.prHub`), with `-PRHubFeedbackPush <chat>` it opens as a tapped push of that feedback
    ///   chat does, and with `-PRHubFeedbackAsks` a third chat's agent has asked a question, so Feedback is badged.
    ///
    /// Each launch starts on empty storage of its own (`PRHubUITestResources`). `-prkit.diffFont face:size` sets one for
    /// the run. `-PRHubAppearance dark` (or `light`) sets the run's appearance whatever the Simulator's is: on CI's
    /// Simulator `XCUIDevice.shared.appearance` left everything light, so every "dark" picture came out light.
    public enum PRHubFixtureEnvironment {
        @MainActor public static func environment(
            usage: @MainActor (UserDefaults) -> UsageAnalytics, testFlightGroup: TestFlightGroup
        ) -> PRHubEnvironment? {
            let arguments = ProcessInfo.processInfo.arguments
            guard let resources = PRHubUITestResources.current else {
                return nil
            }
            if arguments.contains("-PRHubFirstRun") {
                return fakeHosted(signedIn: false, arguments: arguments, usage: usage, resources: resources)
            }
            if arguments.contains("-PRHubHosted") {
                let environment = fakeHosted(signedIn: true, arguments: arguments, usage: usage, resources: resources)
                if arguments.contains("-PRHubSettings") {
                    environment.navigation.selectedTab = .settings
                }
                return environment
            }
            // `-PRHubPaired`, the one fixture mode left.
            let servesFeedback = arguments.contains("-PRHubFeedback")
            let reminderProof = PRHubUITestResources.isAskReminderProof
            let proofOutbox = reminderProof ? AskReminderProofOutbox() : nil
            let worker = URL(string: "https://pr-review.octocat.workers.dev")!
            let features: Set<DeviceFeature> = reminderProof ? [.askAI, .keyLines, .rewrite, .search]
                : [.askAI, .keyLines, .rewrite, .push, .search]
            let environment = PRHubEnvironment.offline(
                config: DeviceConfig(
                    features: servesFeedback ? features.union([.feedback]) : features, login: PRSampleSet.prHubLogin,
                    ai: DeviceConfig.AIModels(features: .init(ask: .sampleAsk))
                ),
                samples: pairedSamples(arguments),
                feedbackSamples: servesFeedback ? (arguments.contains("-PRHubFeedbackAsks") ? .prHubAsking : .prHub) : nil,
                worker: worker,
                isSample: false, usage: usage(resources.defaults), outbox: proofOutbox, testFlightGroup: testFlightGroup,
                storage: resources.storage(), build: .current,
                alertPermission: reminderProof
                    ? PRHubAlertPermission(center: .live, defaults: resources.defaults) : resources.alertPermission(),
                network: PRNetwork(isOnline: true), reminderCenter: reminderProof ? .live : nil,
                reminderInterval: { _ in 20 }
            )
            proofOutbox?.kit = environment.prs
            resources.isolateAlerts(in: environment)
            askStatus(arguments, in: environment)
            seedHandedness(arguments, in: resources.defaults)
            seedQuickLabels(arguments, in: resources.defaults)
            seedTicketWarningLabels(arguments, in: resources.defaults)
            if arguments.contains("-PRHubActiveReviews") {
                resources.defaults.set("active", forKey: "prListPage")
            }
            if let chat = UserDefaults.standard.string(forKey: "PRHubFeedbackPush") {
                environment.openFeedbackChat(chat)
            }
            if arguments.contains("-PRHubSettings") {
                environment.navigation.selectedTab = .settings
            }
            return environment
        }

        /// `-PRHubAskState working|answered|active`: Ask AI chat fixture on acme/web#412. `working` and `answered`
        /// start already surfaced on the list row as if the sheet had been closed; `active` seeds only the PR's
        /// stored chat so opening the PR exercises live hydration on open.
        @MainActor private static func askStatus(_ arguments: [String], in environment: PRHubEnvironment) {
            let ref = PullRequestRef(repo: "acme/web", number: 412)
            switch askStateArgument(arguments) {
            case "working": environment.prs.showAskActivity(on: ref, answered: false)
            case "answered": environment.prs.showAskActivity(on: ref, answered: true)
            default: break
            }
        }

        private static func askStateArgument(_ arguments: [String]) -> String? {
            arguments.firstIndex(of: "-PRHubAskState")
                .flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        }

        /// `-PRHubHandedness left|right`: seeds the handedness preference for fixture runs and screenshots.
        private static func seedHandedness(_ arguments: [String], in defaults: UserDefaults) {
            guard let index = arguments.firstIndex(of: "-PRHubHandedness"),
                  arguments.indices.contains(index + 1)
            else {
                return
            }
            let handedness = Handedness.parse(arguments[index + 1])
            defaults.set(handedness.rawValue, forKey: Handedness.storageKey)
        }

        /// `-PRHubQuickLabels auto-merge,bot:*,needs-qa`: seeds Quick Labels rules for fixture runs and screenshots.
        private static func seedQuickLabels(_ arguments: [String], in defaults: UserDefaults) {
            guard let index = arguments.firstIndex(of: "-PRHubQuickLabels"),
                  arguments.indices.contains(index + 1)
            else {
                return
            }
            PRQuickLabels.parseList(arguments[index + 1]).save(to: defaults)
        }

        /// `-PRHubTicketWarningLabels not-ready,=blocked`: seeds Ticket Warning Labels rules for fixture runs.
        private static func seedTicketWarningLabels(_ arguments: [String], in defaults: UserDefaults) {
            guard let index = arguments.firstIndex(of: "-PRHubTicketWarningLabels"),
                  arguments.indices.contains(index + 1)
            else {
                return
            }
            PRTicketWarningLabels.parseList(arguments[index + 1]).save(to: defaults)
        }

        private static func pairedSamples(_ arguments: [String]) -> PRSampleSet {
            var samples: PRSampleSet = arguments.contains("-PRHubLongDiff") ? .prHubLongDiff : .prHub
            if arguments.contains("-PRHubIssue193") {
                samples = selectionSamples(from: samples, withComment: arguments.contains("-PRHubIssue193Comment"))
            }
            if arguments.contains("-PRHubLongLines") {
                let bytes = UserDefaults.standard.integer(forKey: "PRHubLongLineBytes")
                samples = .prHubLongLines(bytes: bytes > 0 ? bytes : PRHubLongLineSamples.defaultBytes)
            }
            if arguments.contains("-PRHubHiddenLines") {
                samples = .prHubHiddenLines
            }
            if arguments.contains("-PRHubStackedPRs") {
                samples = Self.stackedSamples(from: samples)
            }
            if arguments.contains("-PRHubActiveReviews") {
                samples = Self.activeReviewSamples(from: samples)
            }
            if arguments.contains("-PRHubBlockedStatus") {
                samples = Self.blockedStatusSamples(from: samples)
            }
            #if os(iOS)
                if let response = ProcessInfo.processInfo.environment["PRHubReviewResponse"] {
                    samples.waitForReviewResponse = { await waitForReviewResponse(named: response) }
                    samples.reviewDwell = .seconds(3600)
                }
            #endif
            samples.countReviewSubmissions = arguments.contains("-PRHubCountReviewSubmissions")
            if arguments.contains("-PRHubSlowReview") {
                samples.reviewDelay = .seconds(10)
                samples.reviewDwell = .seconds(3600)
            }
            if arguments.contains("-PRHubPendingAddRefused") {
                samples.refusesLinePendingAdds = "GitHub didn't take the comment. Its line may no longer be in the diff."
            }
            let askRef = PullRequestRef(repo: "acme/web", number: 412)
            switch UserDefaults.standard.string(forKey: "PRHubReviewGeneration") {
            case "pending": samples.reviewGeneration[askRef] = .generating
            case "failed": samples.reviewGeneration[askRef] = .failed
            default: break
            }
            configureAskSamples(&samples, for: askRef, arguments: arguments)
            return samples
        }

        #if os(iOS)
            private static func waitForReviewResponse(named name: String) async {
                let response = AsyncStream<Void>.makeStream()
                var token: Int32 = 0
                let status = notify_register_dispatch(name, &token, .main) { _ in
                    response.continuation.finish()
                }
                guard status == NOTIFY_STATUS_OK else {
                    return
                }
                defer { notify_cancel(token) }
                var iterator = response.stream.makeAsyncIterator()
                _ = await iterator.next()
            }
        #endif

        private static func configureAskSamples(
            _ samples: inout PRSampleSet, for askRef: PullRequestRef, arguments: [String]
        ) {
            let question = PRAskChat.Message(
                id: "q1", role: "you", text: "Does the retry button prevent duplicate submissions?", anchor: nil
            )
            let answer = PRAskChat.Message(
                id: "a1", role: "agent",
                text: """
                Yes. CheckoutView disables the retry button while a retry request is in flight.

                **How duplicate charges are blocked**
                - `CheckoutError.tsx` keeps `isRetrying` true until the promise settles, preventing rapid \
                double-taps from queueing a second request.
                - `payments.ts` reuses the original cart `idempotencyKey` across retries so the gateway \
                returns the cached outcome instead of creating a new charge.
                """,
                anchor: nil
            )
            switch askStateArgument(arguments) {
            case "working":
                samples.askChats[askRef] = PRAskChat(
                    messages: [question], isWorking: true, activity: "Reading the repo", problem: nil, costCents: nil
                )
            case "answered", "active":
                samples.askChats[askRef] = PRAskChat(
                    messages: [question, answer], isWorking: false, activity: nil, problem: nil, costCents: 12
                )
            default:
                break
            }
            if arguments.contains("-PRHubIssue162ApprovalDraft") {
                let draft = PRAskDraft(event: .approve, body: "Sample approval note.", comments: [])
                let proposed = PRAskChat.Message(
                    id: "approval-fixture", role: "agent", text: "Here is the approval draft.",
                    anchor: nil, draft: draft
                )
                samples.askChats[askRef] = PRAskChat(
                    messages: [proposed], isWorking: false, activity: nil, problem: nil, costCents: nil
                )
            }
        }

        /// The cart PR with the merge details a current Worker sends, including a check that hasn't reported.
        private static func blockedStatusSamples(from base: PRSampleSet) -> PRSampleSet {
            let samples = base.samples.map { sample -> PRSampleSet.Sample in
                guard sample.row.repo == "acme/mobile", sample.row.number == 57,
                      var detail = (try? JSONSerialization.jsonObject(with: Data(sample.detail.utf8))) as? [String: Any]
                else {
                    return sample
                }
                detail["mergeDetails"] = [
                    "mergeable": "MERGEABLE", "reviewDecision": "CHANGES_REQUESTED", "queue": NSNull(),
                    "checks": [["name": "integration", "state": "missing"]], "branchRules": [],
                ]
                detail["changeRequesters"] = [PRSampleSet.prHubLogin]
                guard let data = try? JSONSerialization.data(withJSONObject: detail) else {
                    return sample
                }
                return PRSampleSet.Sample(
                    row: sample.row, detail: String(decoding: data, as: UTF8.self), diff: sample.diff,
                    keyLines: sample.keyLines, changeRequestCheck: sample.changeRequestCheck, files: sample.files
                )
            }
            return PRSampleSet(
                samples: samples, mergedReviewed: base.mergedReviewed, mergedMine: base.mergedMine,
                answersOnPhone: base.answersOnPhone
            )
        }

        /// Generic `acme/*` stacked-PR fixture for `-PRHubStackedPRs`: clusters disjoint stack members #2 and #4 of a
        /// 4-PR stack together (with #1 and #3 omitted from Review Pending), keeps a standalone non-stacked PR untouched,
        /// and shows a single visible member of another stack (`Stack 2 of 3`).
        private static func stackedSamples(from base: PRSampleSet) -> PRSampleSet {
            let webStackID = "acme/web#411"
            let mobileStackID = "acme/mobile#56"
            var mapped: [PRSampleSet.Sample] = base.samples.map { sample in
                var row = sample.row
                if row.repo == "acme/web", row.number == 412 {
                    row.stack = PullRequestStack(id: webStackID, position: 2, total: 4)
                    return PRSampleSet.Sample(
                        row: row, detail: sample.detail, diff: sample.diff, keyLines: sample.keyLines,
                        files: sample.files
                    )
                }
                if row.repo == "acme/mobile", row.number == 57 {
                    row.stack = PullRequestStack(id: mobileStackID, position: 2, total: 3)
                    return PRSampleSet.Sample(
                        row: row, detail: sample.detail, diff: sample.diff, keyLines: sample.keyLines,
                        files: sample.files
                    )
                }
                return sample
            }
            if let checkout = base.samples.first(where: { $0.row.repo == "acme/web" && $0.row.number == 412 }) {
                let overdue = Date.now.addingTimeInterval(-36 * 3600).ISO8601Format()
                let topStatus = checkout.row.status.map { status in
                    PullRequestRow.Status(
                        list: "review", author: status.author, checks: "passing", review: "required", merge: "clean",
                        jaiReview: nil, jaiReviewedAt: nil,
                        requestedAt: Date.now.addingTimeInterval(-60 * 3600).ISO8601Format(),
                        reviewDueAt: overdue
                    )
                }
                let topRow = PullRequestRow(
                    repo: "acme/web", number: 414, title: "Persist checkout retry telemetry across sessions",
                    head: checkout.row.head, revision: checkout.row.revision, diff: checkout.row.diff,
                    detail: checkout.row.detail, status: topStatus, keyLines: checkout.row.keyLines,
                    stack: PullRequestStack(id: webStackID, position: 4, total: 4)
                )
                mapped.append(PRSampleSet.Sample(
                    row: topRow, detail: checkout.detail, diff: checkout.diff, keyLines: checkout.keyLines,
                    files: checkout.files
                ))
            }
            return PRSampleSet(
                samples: mapped, mergedReviewed: base.mergedReviewed, mergedMine: base.mergedMine,
                answersOnPhone: base.answersOnPhone
            )
        }

        /// Generic `acme/*` Active reviews fixture for `-PRHubActiveReviews`: seeds Ask AI timestamps and chats on
        /// two open, unapproved PRs (`acme/web#412`, `acme/mobile#57`) plus an approved PR (`acme/web#405`) to verify
        /// approved PRs stay excluded from Active reviews.
        private static func activeReviewSamples(from base: PRSampleSet) -> PRSampleSet {
            let twelveMinutesAgo = Date.now.addingTimeInterval(-12 * 60).ISO8601Format()
            let twoHoursAgo = Date.now.addingTimeInterval(-2 * 3600).ISO8601Format()
            let thirtyMinutesAgo = Date.now.addingTimeInterval(-30 * 60).ISO8601Format()
            let mapped: [PRSampleSet.Sample] = base.samples.map { sample in
                var row = sample.row
                if row.repo == "acme/web", row.number == 412 {
                    row.askChatAt = twelveMinutesAgo
                } else if row.repo == "acme/mobile", row.number == 57 {
                    row.askChatAt = twoHoursAgo
                } else if row.repo == "acme/web", row.number == 405 {
                    row.askChatAt = thirtyMinutesAgo
                } else {
                    return sample
                }
                return PRSampleSet.Sample(
                    row: row, detail: sample.detail, diff: sample.diff, keyLines: sample.keyLines,
                    changeRequestCheck: sample.changeRequestCheck, files: sample.files
                )
            }
            var result = PRSampleSet(
                samples: mapped, mergedReviewed: base.mergedReviewed, mergedMine: base.mergedMine,
                answersOnPhone: base.answersOnPhone
            )
            result.askChats[PullRequestRef(repo: "acme/web", number: 412)] = PRAskChat(
                messages: [
                    PRAskChat.Message(
                        id: "ar-q1", role: "you",
                        text: "Does the retry button guard against double-taps?", anchor: nil
                    ),
                    PRAskChat.Message(
                        id: "ar-a1", role: "agent",
                        text: "Yes, `retrying` disables the button while `retryPayment` is in flight, "
                            + "though a thrown error currently leaves it disabled.",
                        anchor: nil
                    ),
                ],
                isWorking: false, activity: nil, problem: nil, costCents: 8
            )
            result.askChats[PullRequestRef(repo: "acme/mobile", number: 57)] = PRAskChat(
                messages: [
                    PRAskChat.Message(
                        id: "ar-q2", role: "you",
                        text: "Did the latest commit debounce cart writes?", anchor: nil
                    ),
                    PRAskChat.Message(
                        id: "ar-a2", role: "agent",
                        text: "Not yet — `saveCart()` still writes synchronously on every quantity change.",
                        anchor: nil
                    ),
                ],
                isWorking: false, activity: nil, problem: nil, costCents: 6
            )
            return result
        }

        /// The hosted Worker's stand-in: sign-in, sign-out, Delete Account and the Anthropic key answer at once, and the
        /// config says what they did.
        @MainActor private static func fakeHosted(
            signedIn: Bool, arguments: [String], usage: @MainActor (UserDefaults) -> UsageAnalytics,
            resources: PRHubUITestResources
        ) -> PRHubEnvironment {
            let build = PRHubBuild.current
            let worker = build.hostedURL ?? URL(string: "https://prhub.example.workers.dev")!
            let endpoint = WorkerEndpoint(store: resources.endpointStore)
            if signedIn {
                try? endpoint.save(worker)
            }
            let defaults = resources.configurationDefaults
            let state = FakeAccount(arguments: arguments)
            if signedIn {
                defaults.set(try? JSONEncoder().encode(state.config(fresh: false)), forKey: WorkerConnection.configKey)
            }
            let denied = arguments.contains("-PRHubSignInDenied")
            let hosted = WorkerConnection.Hosted(
                worker: worker,
                signIn: {
                    try await HostedSignIn(worker: worker, authenticate: { start, host in
                        let appState = URLComponents(url: start, resolvingAgainstBaseURL: false)?.queryItems?
                            .first { $0.name == "state" }?.value ?? ""
                        try await Task.sleep(for: .milliseconds(600))
                        let answer = denied ? "error=access_denied&state=\(appState)" : "code=one-time&state=\(appState)"
                        return URL(string: "https://\(host)\(SignInAttempt.callbackPath)?\(answer)")!
                    }, finish: { _, _ in
                        SignInResult(secret: "4242.screenshots", login: PRSampleSet.prHubLogin, userId: "4242")
                    }).run()
                },
                saveSecret: { _ in state.signIn() },
                signOut: {},
                deleteAccount: { try await Task.sleep(for: .milliseconds(600)) },
                setAnthropicKey: { _ in
                    try await Task.sleep(for: .milliseconds(600))
                    state.setKey(true)
                    return .init(anthropicKey: true, askAI: state.askProblem == nil, askProblem: state.askProblem)
                },
                removeAnthropicKey: { state.setKey(false) },
                setLinearKey: { _ in state.setLinearKey(true) },
                removeLinearKey: { state.setLinearKey(false) }
            )
            let connection = WorkerConnection(
                endpoint: endpoint,
                pairing: DevicePairing(
                    pair: { _, _ in throw PairingClient.Failure.server("pairing_code_invalid", 401) },
                    save: { _ in }
                ),
                fetchConfig: { fresh in state.config(fresh: fresh) }, forgetSecret: {}, defaults: defaults, build: build,
                usage: UsageAnalytics(hasProject: false, sink: nil, defaults: defaults), hosted: hosted
            )
            let samples: PRSampleSet = if arguments.contains("-PRHubHostedEmpty") {
                PRSampleSet(samples: [], mergedReviewed: [], mergedMine: [], answersOnPhone: true)
            } else if arguments.contains("-PRHubAskSetupDenied") {
                Self.uncachedReviewSamples
            } else {
                .prHub
            }
            let environment = PRHubEnvironment(
                connection: connection, storage: resources.storage(sampleConfiguration: resources.sampleDefaults),
                alertPermission: resources.alertPermission(), samples: samples, usage: usage(resources.defaults),
                network: PRNetwork(isOnline: true)
            )
            resources.isolateAlerts(in: environment)
            return environment
        }

        private static var uncachedReviewSamples: PRSampleSet {
            let samples = PRSampleSet.prHub
            let uncached = samples.samples.map { sample in
                var row = sample.row
                row.keyLines = nil
                return PRSampleSet.Sample(
                    row: row, detail: sample.detail, diff: sample.diff, keyLines: sample.keyLines,
                    changeRequestCheck: sample.changeRequestCheck, files: sample.files
                )
            }
            return PRSampleSet(
                samples: uncached, mergedReviewed: samples.mergedReviewed, mergedMine: samples.mergedMine,
                answersOnPhone: true
            )
        }
    }

    extension PRHubFixtureEnvironment {
        /// The checkout PR with distinct Markdown blocks on the page and inside the diff.
        private static func selectionSamples(from base: PRSampleSet, withComment: Bool) -> PRSampleSet {
            let samples = base.samples.map { sample -> PRSampleSet.Sample in
                guard sample.row.number == 412 else {
                    return sample
                }
                var detail = sample.detail
                    .replacingOccurrences(
                        of: #""name": "test", "state": "success","# + "\n             " + #""url": null"#,
                        with: #""name": "Checkout regression", "state": "success", "url": "https://example.invalid/check""#
                    )
                    .replacingOccurrences(of: "## What this does", with: "## Checkout recovery")
                    .replacingOccurrences(
                        of: "end. The retry calls",
                        with: "end.\\n\\nbegin begin\\n\\nA paragraph with **bold**, `code` and 🧭.\\n\\nfinish finish\\n\\nThe retry calls"
                    )
                if withComment {
                    detail = detail.replacingOccurrences(
                        of: "Should a retry stop after a few tries?",
                        with: "Please check the limit.\\n\\nA retry should stop eventually.\\n\\n- Keep the cart."
                    )
                    .replacingOccurrences(
                        of: #""path": "src/checkout/payments.ts", "line": 13"#,
                        with: #""path": "src/checkout/CheckoutError.tsx", "line": 9"#
                    )
                }
                return PRSampleSet.Sample(
                    row: sample.row, detail: detail, diff: sample.diff, keyLines: sample.keyLines,
                    changeRequestCheck: sample.changeRequestCheck, files: sample.files
                )
            }
            return PRSampleSet(
                samples: samples, mergedReviewed: base.mergedReviewed, mergedMine: base.mergedMine,
                answersOnPhone: base.answersOnPhone
            )
        }
    }

    /// The reminder proof uses the real notification center, but the Ask never leaves the fixture.
    @MainActor
    private final class AskReminderProofOutbox: PRKitOutbox {
        weak var kit: PRKitController?

        private static let chat = Data("""
        {"messages":[{"id":"ask","role":"you","text":"Explain this PR."},
        {"id":"answer","role":"agent","text":"Fixture answer."}],"isWorking":false}
        """.utf8)

        func enqueue(_ job: PROutboxJob) async throws -> String {
            guard case .question = job else {
                throw URLError(.unsupportedURL)
            }
            let identifier = UUID().uuidString
            kit?.outboxAnswered(id: identifier, data: Self.chat)
            return identifier
        }

        func isQueued(_: PROutboxJob.Kind, about _: PullRequestRef) -> Bool {
            false
        }
    }

    /// What the fake hosted Worker holds for its one person.
    private final class FakeAccount: Sendable {
        /// Where the PRHub App is installed for the person (`-PRHubInstallations`).
        enum Installations: Sendable {
            case some, none, onReturn, onRefresh

            init(_ argument: String?) {
                switch argument {
                case "none": self = .none
                case "onReturn": self = .onReturn
                case "onRefresh": self = .onRefresh
                default: self = .some
                }
            }
        }

        private struct State {
            var signedOut: Bool
            var linearKey = false
            var anthropicKey: Bool
            var installations: Installations
            var hasLeft = false
            var hasRefreshed = false
        }

        private let state: Mutex<State>
        let askProblem: String?

        /// `-PRHubSignedOut` and `-PRHubInstallations`; the Anthropic key starts unset.
        init(arguments: [String]) {
            askProblem = arguments.contains("-PRHubAskSetupDenied")
                ? "Anthropic denied this key access to Claude Managed Agents. Ask your Anthropic admin for access, "
                + "then save the key again. Key lines still work."
                : nil
            state = Mutex(State(
                signedOut: arguments.contains("-PRHubSignedOut"), anthropicKey: false,
                installations: Installations(UserDefaults.standard.string(forKey: "PRHubInstallations"))
            ))
            watchForGitHub()
        }

        /// The app leaving the foreground stands in for the person going to GitHub to install the App.
        private func watchForGitHub() {
            #if os(iOS)
                NotificationCenter.default.addObserver(
                    forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
                ) { [self] _ in state.withLock { $0.hasLeft = true } }
            #endif
        }

        private static let own = GitHubInstallation(
            account: PRSampleSet.prHubLogin, accountType: .user, installationID: 101, repositorySelection: .all
        )
        private static let acme = GitHubInstallation(
            account: "acme", accountType: .organization, installationID: 202, repositorySelection: .selected, repoCount: 2
        )
        private static let initech = GitHubInstallation(
            account: "initech", accountType: .organization, installationID: 303, repositorySelection: .all, suspended: true
        )

        private static func installations(_ state: State) -> [GitHubInstallation]? {
            switch state.installations {
            case .some: [own, acme, initech]
            case .none: []
            case .onReturn: state.hasLeft ? [own, acme] : [own]
            case .onRefresh: state.hasRefreshed ? [own, acme] : nil
            }
        }

        func config(fresh: Bool) -> DeviceConfig {
            let now = state.withLock { state in
                if fresh {
                    state.hasRefreshed = true
                }
                return state
            }
            let problem = now.anthropicKey ? askProblem : nil
            var ai: Set<DeviceFeature> = now.anthropicKey ? [.keyLines, .rewrite] : []
            if now.anthropicKey, problem == nil {
                ai.insert(.askAI)
            }
            return DeviceConfig(
                features: ai.union([.push, .webhooks, .search]), login: PRSampleSet.prHubLogin, hosted: true,
                account: DeviceConfig.Account(
                    state: now.signedOut ? .signedOut : .signedIn, login: PRSampleSet.prHubLogin, userId: "4242",
                    anthropicKey: now.anthropicKey, reason: now.signedOut ? "revoked" : nil, linearKey: now.linearKey
                ),
                installations: now.signedOut ? nil : Self.installations(now),
                ai: ai.contains(.askAI) ? DeviceConfig.AIModels(features: .init(ask: .sampleAsk)) : nil,
                aiKeyRequired: !now.signedOut && !now.anthropicKey, askSetupProblem: now.signedOut ? nil : problem
            )
        }

        func signIn() {
            state.withLock { $0.signedOut = false }
        }

        func setLinearKey(_ isSet: Bool) {
            state.withLock { $0.linearKey = isSet }
        }

        func setKey(_ isSet: Bool) {
            state.withLock { $0.anthropicKey = isSet }
        }
    }

    extension PRSampleSet {
        /// The samples, with three more PRs first on For review: one file longer than any phone's screen, three such
        /// files, and one such file with key lines down it.
        static let prHubLongDiff = PRSampleSet(
            samples: [longDiff, longFiles, longKeyLines] + prHub.samples, mergedReviewed: [], mergedMine: [],
            answersOnPhone: true
        )

        private static let longDiffMembers = (1 ... 30).map { "member_\($0)" }

        private static let longDiff = PRHubSample(
            repo: "acme/infra", number: 31, title: "Give the deploy team access to staging", list: "review",
            author: "mona", checks: "passing", review: "required", merge: "clean",
            body: "Adds an access membership for each of the deploy team.",
            diff: """
            diff --git a/zero-trust/cloudflare/access/deploy_memberships.tf b/zero-trust/cloudflare/access/deploy_memberships.tf
            --- /dev/null
            +++ b/zero-trust/cloudflare/access/deploy_memberships.tf
            @@ -0,0 +1,\(longDiffMembers.count * 5) @@

            """ + longDiffMembers.map { name in
                "+resource \"access_membership\" \"\(name)\" {\n+  group  = \"deploy\"\n+  member = \"\(name)\"\n+}\n+\n"
            }.joined(),
            keyLines: #"{"items": [], "context": 100, "leftOut": []}"#, comment: nil
        ).sample

        private static func longFile(_ path: String) -> String {
            """
            diff --git a/\(path) b/\(path)
            --- /dev/null
            +++ b/\(path)
            @@ -0,0 +1,\(longDiffMembers.count * 5) @@

            """ + longDiffMembers.map { name in
                "+resource \"access_membership\" \"\(name)\" {\n+  group  = \"deploy\"\n+  member = \"\(name)\"\n+}\n+\n"
            }.joined()
        }

        /// Three files, each longer than the screen: folding one from its pinned header, read from inside it.
        private static let longFiles = PRHubSample(
            repo: "acme/infra", number: 32, title: "Give every team access to staging", list: "review",
            author: "mona", checks: "passing", review: "required", merge: "clean",
            body: "Adds an access membership for each of three teams.",
            diff: ["deploy", "data", "support"].map { longFile("zero-trust/\($0)_memberships.tf") }.joined(),
            keyLines: #"{"items": [], "context": 100, "leftOut": []}"#, comment: nil
        ).sample

        /// One file longer than the screen with a key line near its top, its middle and its foot: the key lines strip
        /// over the pinned header with the bars shown and hidden, and a pill that jumps down the file.
        private static let longKeyLines = PRHubSample(
            repo: "acme/infra", number: 34, title: "Let the deploy team read staging logs", list: "review",
            author: "mona", checks: "passing", review: "required", merge: "clean",
            body: "Adds a log reader membership for each of the deploy team.",
            diff: longFile("zero-trust/log_readers.tf"),
            keyLines: #"""
            {"items": [
              {"path": "zero-trust/log_readers.tf", "line": 13, "side": "RIGHT", "kind": "risk",
               "why": "member_3 reads every staging log, the deploy keys' too."},
              {"path": "zero-trust/log_readers.tf", "line": 78, "side": "RIGHT", "kind": "decision",
               "why": "The group is deploy, not a log readers group of its own."},
              {"path": "zero-trust/log_readers.tf", "line": 143, "side": "RIGHT", "kind": "logic",
               "why": "The last member closes the list; nothing removes a member who leaves."}
            ], "context": 100, "leftOut": []}
            """#, comment: nil
        ).sample
    }
#endif
