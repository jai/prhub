import DurableNetworking
import FeatureKit
import Foundation

/// "Try with sample PRs": PRHub with no pr-worker, for anyone who has not deployed one yet, App Review included. The
/// repos and people are made up (`acme/*`, `octocat`); nothing is read from or sent to GitHub. A review or a comment
/// stays on the phone, and says so.
extension PRHubEnvironment {
    public static func sample(
        usage: UsageAnalytics, storage: PRHubStorage, build: PRHubBuild, alertPermission: PRHubAlertPermission,
        network: PRNetwork? = nil
    ) -> PRHubEnvironment {
        offline(
            config: DeviceConfig(features: [.keyLines], login: PRSampleSet.prHubLogin),
            samples: .prHub, isSample: true, usage: usage,
            storage: storage, build: build, alertPermission: alertPermission, network: network
        )
    }

    /// PRHub over a Worker that is not there: a connection that counts as paired, `config` as its Worker's, and no
    /// pairing. The samples' environment, and the screenshots' `-PRHubPaired`. The config is kept in
    /// `storage.sampleConfiguration`. Nothing is sent to `worker`; the samples' is a name that resolves nowhere.
    static func offline(
        config: DeviceConfig, access: PRViewerAccess = .offline, samples: PRSampleSet? = nil,
        feedbackSamples: FeatureSamples? = nil, worker: URL = URL(string: "https://samples.prhub.invalid")!,
        isSample: Bool, usage: UsageAnalytics, outbox: (any PRKitOutbox)? = nil, checksUpdates: Bool = false,
        testFlightGroup: TestFlightGroup = .public, transport: (any HTTPTransport)? = nil, storage: PRHubStorage,
        build: PRHubBuild, alertPermission: PRHubAlertPermission, network: PRNetwork? = nil,
        reminderCenter: PRHubAskReminders.Center? = nil,
        reminderInterval: @escaping @MainActor (PRHubAskReminders.Delay) -> TimeInterval = { TimeInterval($0.rawValue * 60) }
    ) -> PRHubEnvironment {
        let defaults = storage.sampleConfiguration
        defaults.set(try? JSONEncoder().encode(config), forKey: WorkerConnection.configKey)
        let connection = WorkerConnection(
            endpoint: WorkerEndpoint(fixed: worker),
            pairing: DevicePairing(pair: { _, _ in throw URLError(.badURL) }, save: { _ in }),
            fetchConfig: { _ in config }, forgetSecret: {}, defaults: defaults, build: build,
            usage: UsageAnalytics(hasProject: false, sink: nil, defaults: defaults)
        )
        return PRHubEnvironment(
            connection: connection, storage: storage, alertPermission: alertPermission, access: access,
            samples: samples, isSample: isSample, usage: usage, outbox: outbox,
            update: PRHubUpdate(group: testFlightGroup, defaults: defaults, isEnabled: checksUpdates, usage: usage),
            transport: transport, network: network, feedbackSamples: feedbackSamples,
            reminderCenter: reminderCenter, reminderInterval: reminderInterval
        )
    }
}

extension PRSampleSet {
    /// The GitHub login PRHub's samples act as.
    static let prHubLogin = "octocat"

    /// PRHub's samples: four on For review (one past its review deadline, one waiting on the user's own change
    /// request, one already approved) and two of the user's own on My PRs. Each has a description, checks, a
    /// conversation, a diff and key lines.
    static let prHub = PRSampleSet(
        samples: [
            PRHubSample(
                repo: "acme/web", number: 412, title: "Show a retry button when checkout fails", list: "review",
                author: "mona", checks: "passing", review: "required", merge: "clean", requestedHoursAgo: 3,
                body: "## What this does\\n\\nWhen a payment fails, checkout now shows **Try again** instead of a dead "
                    + "end. The retry calls `retryPayment`, which the server treats as the same payment.\\n\\n"
                    + "- [x] Tested with a declined test card\\n- [ ] Tested on a slow network\\n\\nFixes WEB-31",
                diff: checkoutDiff, keyLines: checkoutKeyLines,
                comment: ("hubot", "Should the button say why it failed?"), tickets: checkoutTickets,
                pendingReview: checkoutPendingReview, files: ["src/checkout/payments.ts": checkoutPayments]
            ).sample,
            PRHubSample(
                repo: "acme/api", number: 88, title: "Rate-limit the password reset endpoint [API-88] [SEC-12]",
                list: "review", author: "hubot", checks: "failing", review: "required", merge: "behind",
                dueHoursAgo: 26, requestedHoursAgo: 50, body: rateLimitBody,
                diff: rateLimitDiff, keyLines: rateLimitKeyLines, comment: nil,
                bot: #"{"login": "mona", "name": "Mona Lisa", "avatarUrl": null, "source": "body"}"#,
                tickets: rateLimitTickets
            ).sample,
            PRHubSample(
                repo: "acme/mobile", number: 57, title: "fix: Keep the cart when the app is closed", list: "review",
                author: "ada-l", checks: "passing", review: "changes_requested", merge: "blocked",
                requestedHoursAgo: 8, yourReview: "changes_requested",
                body: "The cart was cleared on exit. It is now saved to storage on every change and restored at "
                    + "launch.",
                diff: cartDiff, keyLines: cartKeyLines, comment: ("octocat", "Can we save less often than every tap?"),
                changeRequestCheck: cartChangeRequestCheck
            ).sample,
            PRHubSample(
                repo: "acme/web", number: 405, title: "docs: Explain the local setup", list: "reviewed",
                author: "grace-h", checks: "passing", review: "approved", merge: "clean", yourReview: "approved",
                body: "Adds the two commands a new contributor needs to run the app locally.",
                diff: readmeDiff, keyLines: readmeKeyLines, comment: nil
            ).sample,
            PRHubSample(
                repo: "acme/web", number: 415, title: "feat: Dark mode for the settings page", list: "mine",
                author: PRSampleSet.prHubLogin, checks: "pending", review: "required", merge: "behind",
                body: "Follows the system appearance on the settings page. The rest of the app comes next.",
                diff: themeDiff, keyLines: themeKeyLines, comment: ("mona", "Looks good on my phone in dark mode.")
            ).sample,
            PRHubSample(
                repo: "octocat/dotfiles", number: 12, title: "Add a fish shell prompt", list: "mine",
                author: PRSampleSet.prHubLogin, checks: "passing", review: "none", merge: "clean",
                body: "A short prompt: the current folder in cyan, then `>`.",
                diff: fishDiff, keyLines: fishKeyLines, comment: nil
            ).sample,
        ],
        mergedReviewed: [], mergedMine: [], answersOnPhone: true
    )

    /// A review started on github.com and not submitted: one comment on a line of the diff, one on a whole file.
    private static let checkoutPendingReview = """
    {"id": "sample-pending-412", "body": "", "comments": [
      {"id": "sample-pending-412-1", "path": "src/checkout/payments.ts", "line": 13, "side": "RIGHT",
       "body": "Should a retry stop after a few tries?", "createdAt": "\(Date.now.addingTimeInterval(-7200).ISO8601Format())",
       "outdated": false, "thread": null, "file": false},
      {"id": "sample-pending-412-2", "path": "src/checkout/CheckoutError.tsx", "line": null, "side": "RIGHT",
       "body": "This file could use a test for the retry.",
       "createdAt": "\(Date.now.addingTimeInterval(-3600).ISO8601Format())",
       "outdated": false, "thread": null, "file": true}]}
    """

    /// The ticket the checkout retry's description fixes, as the Worker has it from Linear.
    private static let checkoutTickets = """
    [{"key": "WEB-31", "url": "https://linear.app/acme/issue/WEB-31",
      "title": "Let shoppers retry a failed payment", "state": "In Review", "state_type": "started",
      "state_color": "#0f783c", "assignee": "Alex Doe", "labels": ["not-ready", "checkout"], "found": true}]
    """

    /// The two tickets the rate limit's title names, as the Worker has them from Linear: one assigned, one not yet.
    private static let rateLimitTickets = """
    [{"key": "API-88", "url": "https://linear.app/acme/issue/API-88", "title": "Throttle password reset emails",
      "state": "In Progress", "state_type": "started", "state_color": "#f2c94c", "assignee": "Mona Lisa",
      "delegate": "Acme Agent", "labels": ["security", "backend"], "found": true},
     {"key": "SEC-12", "url": "https://linear.app/acme/issue/SEC-12", "title": "Stop reset email floods",
      "state": "Todo", "state_type": "unstarted", "state_color": "#e2e2e2", "labels": ["blocked"], "found": true}]
    """

    /// GitHub's Markdown at full stretch, as a big repo's descriptions have it: a table with aligned columns, tasks,
    /// code, a quote and a fold. Escaped for the detail's JSON.
    private static let rateLimitBody = """
    Limits password reset requests to five an hour for each email address, so the endpoint can't be used to \
    flood someone's inbox.

    | Requests in an hour, per email address | Today | This PR |
    | :--- | :---: | ---: |
    | 1 to 5 | Sent | Sent |
    | 6 and over | Sent, every time | **429**, with ~~no~~ a `Retry-After` |

    - [x] Unit tests for the window's edges
    - [ ] Tried against staging

    ```ts
    if (await limiter.count(email, { window: '1h' }) >= 5) return tooMany(res, 'Try again in an hour')
    ```

    > The limit counts by email address, not by IP, so a shared office network is never locked out.

    <details><summary>How the window is kept</summary>

    Each request adds a row with its time; rows older than an hour drop out when the next one is counted.
    </details>
    """.replacingOccurrences(of: "\n", with: "\\n")

    private static let checkoutDiff = """
    diff --git a/src/checkout/CheckoutError.tsx b/src/checkout/CheckoutError.tsx
    --- a/src/checkout/CheckoutError.tsx
    +++ b/src/checkout/CheckoutError.tsx
    @@ -1,5 +1,17 @@
     import { useState } from "react";
    +import { retryPayment } from "./payments";
     // Shown when the payment step fails.
     export function CheckoutError({ order }) {
    -  return <p>Payment failed. Please try again later.</p>;
    +  const [retrying, setRetrying] = useState(false);
    +  const retry = async () => {
    +    setRetrying(true);
    +    await retryPayment(order.id);
    +    setRetrying(false);
    +  };
    +  return (
    +    <div role="alert">
    +      <p>Payment failed.</p>
    +      <button onClick={retry} disabled={retrying}>Try again</button>
    +    </div>
    +  );
     }
    diff --git a/src/checkout/payments.ts b/src/checkout/payments.ts
    --- a/src/checkout/payments.ts
    +++ b/src/checkout/payments.ts
    @@ -10,2 +10,6 @@ export async function pay(order) {
       return api.post(`/orders/${order.id}/pay`);
     }
    +// The server ignores a second payment for the same order.
    +export async function retryPayment(orderId) {
    +  return api.post(`/orders/${orderId}/pay`, { retry: true });
    +}

    """

    /// `payments.ts` at the PR's head: its diff starts at line 10, so the lines over it and under it are read from here.
    private static let checkoutPayments = """
    import { api } from "../api";
    import { track } from "../analytics";

    // Payments for an order: the first try, and a retry after a failure.

    const timeout = 15_000;

    // Charges the order's card. The server answers once the bank has.
    export async function pay(order) {
      return api.post(`/orders/${order.id}/pay`);
    }
    // The server ignores a second payment for the same order.
    export async function retryPayment(orderId) {
      return api.post(`/orders/${orderId}/pay`, { retry: true });
    }

    // Told to analytics once the bank has answered.
    export function paid(order) {
      track("order_paid", { id: order.id, total: order.total });
    }

    """

    private static let checkoutKeyLines = """
    {"items": [{"path": "src/checkout/CheckoutError.tsx", "line": 9, "side": "RIGHT", "kind": "risk",
                "why": "If retryPayment throws, retrying stays true and the button stays disabled.",
                "severity": "blocker", "suggestedFix": "Wrap retryPayment in try-catch and reset retrying on failure."},
               {"path": "src/checkout/payments.ts", "line": 12, "side": "RIGHT", "kind": "decision",
                "why": "The retry relies on the server ignoring a second payment. Is that guaranteed?",
                "severity": "should_fix", "suggestedFix": "Add an idempotency key to the retry request.",
                "alternative": "Use the Payments SDK built-in retry", "alternativeWhy": "The PR rolls its own retry instead of the SDK method."}],
     "summary": {"risk": "medium", "riskWhy": "A retry can pay twice if the server doesn't ignore repeats.",
                 "points": ["Adds a Retry button when a payment fails", "Retries through a new retryPayment call",
                            "Disables the button while a retry runs"],
                 "bugs": [{"path": "src/checkout/CheckoutError.tsx", "line": 9, "side": "RIGHT",
                           "why": "A thrown retry leaves the button disabled for good."}],
                 "requirements": {"state": "mismatch", "tickets": ["WEB-31"],
                                  "gaps": ["No limit on how many times a payment can be retried"]},
                 "slop": {"isSlop": true, "tells": ["Hype words: robust, seamless", "Lists each file it touched"]},
                 "proof": {"holds": false, "evidence": "The diff adds retryPayment but does not guard against a thrown error."},
                 "tests": {"quality": "missing", "evidence": "No test file changed in this PR."}},
     "context": 100, "leftOut": []}
    """

    private static let rateLimitDiff = """
    diff --git a/app/routes/password_reset.py b/app/routes/password_reset.py
    --- a/app/routes/password_reset.py
    +++ b/app/routes/password_reset.py
    @@ -1,6 +1,9 @@
     from flask import Blueprint, request
    +from app.limits import limiter
     bp = Blueprint("password_reset", __name__)
     @bp.post("/password-reset")
    +@limiter.limit("5 per hour", key_func=lambda: request.form["email"])
     def reset():
    -    send_reset_email(request.form["email"])
    +    email = request.form["email"]
    +    send_reset_email(email)
         return "", 204

    """

    private static let rateLimitKeyLines = """
    {"items": [{"path": "app/routes/password_reset.py", "line": 5, "side": "RIGHT", "kind": "risk",
                "why": "The limit is per email, so one client can still try many addresses. Add a limit per IP too?"}],
     "summary": {"risk": "low", "riskWhy": "One small, contained limit on password resets.",
                 "points": ["Limits password reset requests per email", "Answers 429 past the limit"], "bugs": [],
                 "requirements": {"state": "multiple", "tickets": ["API-88", "SEC-12"], "gaps": []}},
     "context": 100, "leftOut": []}
    """

    private static let cartDiff = """
    diff --git a/src/cart/store.ts b/src/cart/store.ts
    --- a/src/cart/store.ts
    +++ b/src/cart/store.ts
    @@ -1,3 +1,5 @@
     export const cart = createStore({ items: [] });
    -export const clearOnExit = () => cart.reset();
    +const key = "cart";
    +cart.subscribe((state) => storage.set(key, JSON.stringify(state)));
    +export const restore = () => cart.set(JSON.parse(storage.get(key) ?? '{"items": []}'));
     export const total = () => cart.get().items.reduce((sum, item) => sum + item.price, 0);

    """

    private static let cartKeyLines = """
    {"items": [{"path": "src/cart/store.ts", "line": 3, "side": "RIGHT", "kind": "risk",
                "why": "Every change writes the whole cart to storage, on every tap."},
               {"path": "src/cart/store.ts", "line": 4, "side": "RIGHT", "kind": "decision",
                "why": "A saved cart is trusted as it is. What if a price changed since it was saved?"}],
     "context": 100, "leftOut": []}
    """

    private static let readmeDiff = """
    diff --git a/README.md b/README.md
    --- a/README.md
    +++ b/README.md
    @@ -1,2 +1,4 @@
     # acme/web
    -Run the app.
    +## Run it locally
    +1. npm install
    +2. npm run dev, then open http://localhost:3000

    """

    private static let readmeKeyLines = """
    {"items": [{"path": "README.md", "line": 4, "side": "RIGHT", "kind": "decision",
                "why": "Port 3000 is named here. Is it the port the dev server uses?"}],
     "context": 100, "leftOut": []}
    """

    private static let themeDiff = """
    diff --git a/src/settings/theme.css b/src/settings/theme.css
    --- a/src/settings/theme.css
    +++ b/src/settings/theme.css
    @@ -1,4 +1,7 @@
     .settings {
       background: white;
       color: #222;
    +}
    +@media (prefers-color-scheme: dark) {
    +  .settings { background: #111; color: #eee; }
     }

    """

    private static let themeKeyLines = """
    {"items": [{"path": "src/settings/theme.css", "line": 6, "side": "RIGHT", "kind": "decision",
                "why": "Dark mode follows the system only. Should there be a switch in the app too?"}],
     "context": 100, "leftOut": []}
    """

    private static let fishDiff = """
    diff --git a/fish/config.fish b/fish/config.fish
    --- a/fish/config.fish
    +++ b/fish/config.fish
    @@ -1,2 +1,6 @@
     set -g fish_greeting
     set -gx EDITOR nvim
    +function fish_prompt
    +    set_color cyan; echo -n (prompt_pwd)
    +    set_color normal; echo -n ' > '
    +end

    """

    private static let fishKeyLines = """
    {"items": [{"path": "fish/config.fish", "line": 4, "side": "RIGHT", "kind": "decision",
                "why": "The full path can get long. prompt_pwd shortens it already."}],
     "context": 100, "leftOut": []}
    """

    private static let cartChangeRequestCheck: String = {
        let checkedAt = Date.now.addingTimeInterval(-3600).ISO8601Format()
        let requestedAt = Date.now.addingTimeInterval(-86400).ISO8601Format()
        let reRequestedAt = Date.now.addingTimeInterval(-8 * 3600).ISO8601Format()
        return """
        {"verdict": "addressed",
         "summary": "Added a launch-restore test and explained why saving on every cart mutation stays lightweight.",
         "items": [
           {"point": "Add a test for a cart restored at launch",
            "status": "fixed",
            "note": "Added cartRestoreOnLaunch test covering persisted items on relaunch."},
           {"point": "Save less often than every tap",
            "status": "replied",
            "note": "Author noted cart writes are small async JSON updates and debouncing risks losing the last tap."}],
         "checkedAt": "\(checkedAt)",
         "head": "sample-57",
         "checkKey": "0000000000000057",
         "requestedChangesAt": "\(requestedAt)",
         "reRequestedAt": "\(reRequestedAt)"}
        """
    }()
}

/// One of PRHub's sample PRs, written out as the mirror would hold it. Debug builds add a long one (`-PRHubLongDiff`).
struct PRHubSample {
    let repo: String
    let number: Int
    let title: String
    /// `review`, `reviewed` or `mine`.
    let list: String
    let author: String
    let checks: String
    let review: String
    let merge: String
    var dueHoursAgo: Double?
    var requestedHoursAgo: Double?
    /// The user's own last review, on the For review list.
    var yourReview: String?
    /// Markdown, with its newlines escaped for JSON.
    let body: String
    let diff: String
    let keyLines: String
    /// Someone's comment on the PR: login and words.
    let comment: (String, String)?
    /// Set, the author is a bot that opened the PR for this person (the detail's `requestedBy`).
    var bot: String?
    /// The detail's `tickets`, as JSON.
    var tickets = "[]"
    /// The detail's `pendingReview`, as JSON: the user's review not submitted yet. Every sample carries the key, as a
    /// Worker that reads pending reviews does.
    var pendingReview = "null"
    /// Changed files' texts at the PR's head, by path, for the lines the diff leaves out. A file not named here has
    /// the text its diff shows: right where the diff starts at the file's first line and runs to its last.
    var files: [String: String] = [:]
    /// `PRChangeRequestCheck` JSON, when the sample demonstrates a re-requested change-request AI check.
    var changeRequestCheck: String?

    /// The row's tickets: the detail's tickets Linear has. Each sample's are all its title's, or one from its
    /// description, which is what the Worker picks for them.
    private var rowTickets: [PRListTicket] {
        let all = try? JSONDecoder().decode([PRListTicket].self, from: Data(tickets.utf8))
        return (all ?? []).filter { $0.found == true }
    }

    /// The person the row leads with, as the Worker sends them on a bot's row: the detail's `requestedBy`.
    private var requestedBy: PRListPerson? {
        bot.flatMap { try? JSONDecoder().decode(PRListPerson.self, from: Data($0.utf8)) }
    }

    var sample: PRSampleSet.Sample {
        let reviewedAt = yourReview.map { _ in Date.now.addingTimeInterval(-86400).ISO8601Format() }
        let requestedAt = requestedHoursAgo.map { Date.now.addingTimeInterval(-$0 * 3600).ISO8601Format() }
        let decodedCheck = changeRequestCheck.flatMap {
            try? JSONDecoder().decode(PRChangeRequestCheck.self, from: Data($0.utf8))
        }
        let changeRequest: PRChangeRequestInfo? = if yourReview == "changes_requested" {
            PRChangeRequestInfo(
                requestedAt: reviewedAt, reRequested: list == "review",
                reRequestedAt: list == "review" ? requestedAt : nil,
                checkKey: decodedCheck?.checkKey, check: decodedCheck?.summaryRow
            )
        } else {
            nil
        }
        let row = PullRequestRow(
            repo: repo, number: number, title: title, head: "sample-\(number)", revision: "sample", diff: .ready,
            detail: "sample",
            status: PullRequestRow.Status(
                list: list, author: author, checks: checks, review: review, merge: merge, jaiReview: yourReview,
                jaiReviewedAt: reviewedAt, requestedAt: requestedAt,
                reviewDueAt: dueHoursAgo.map { Date.now.addingTimeInterval(-$0 * 3600).ISO8601Format() },
                requestedBy: requestedBy,
                agent: requestedBy.flatMap { _ in rowTickets.first { $0.delegate != nil } }
                    .map { PRListPerson(name: $0.delegate, avatarUrl: $0.delegateAvatar) },
                changeRequest: changeRequest
            ),
            keyLines: PRKeyLines.defaultContext, ticket: rowTickets.first, tickets: rowTickets
        )
        return PRSampleSet.Sample(
            row: row, detail: detail, diff: diff, keyLines: keyLines, changeRequestCheck: changeRequestCheck,
            files: Self.shownTexts(in: diff).merging(files) { _, given in given }
        )
    }

    /// Each file's new side as its diff shows it: every unchanged and added line of its hunks, in order.
    static func shownTexts(in diff: String) -> [String: String] {
        var texts: [String: String] = [:]
        var path: String?
        var inHunk = false
        for line in diff.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("diff --git ") {
                path = nil
                inHunk = false
            } else if !inHunk, line.hasPrefix("+++ b/") {
                path = String(line.dropFirst(6))
            } else if line.hasPrefix("@@") {
                inHunk = true
            } else if inHunk, let path, line.hasPrefix("+") || line.hasPrefix(" ") {
                texts[path, default: ""] += line.dropFirst() + "\n"
            }
        }
        return texts
    }

    /// The diff's lines that start with `prefix`, its file headers aside.
    private func count(_ prefix: String) -> Int {
        diff.split(separator: "\n")
            .filter { $0.hasPrefix(prefix) && !$0.hasPrefix("+++") && !$0.hasPrefix("---") }
            .count
    }

    /// Checks as a big repo has them: one job name in two workflows, and a job's matrix legs beside its own check.
    private static let groupedChecks = (
        [#"{"name": "detect-changes", "state": "success", "url": null, "required": false, "workflow": "CI"}"#,
         #"{"name": "detect-changes", "state": "skipped", "url": null, "required": false, "workflow": "Preview"}"#,
         #"{"name": "visual proof", "state": "success", "url": null, "required": false, "workflow": "Visual Proof"}"#]
            + (1 ... 4).map {
                #"{"name": "visual proof (web \#($0)/4)", "state": "success", "url": null, "required": false, "#
                    + #""workflow": "Visual Proof"}"#
            }
    ).joined(separator: ", ")

    /// GitHub's decision for the row's review, so the PR's page says what its row says. None where no review is needed.
    private var decision: String? {
        switch review {
        case "approved": "APPROVED"
        case "changes_requested": "CHANGES_REQUESTED"
        case "none": nil
        default: "REVIEW_REQUIRED"
        }
    }

    /// Who is on the review, in the state the row's review gives them: on the user's own PR a teammate, else the user.
    private var reviewers: String {
        let reviewer = { (login: String, state: String) in
            #"{"login": "\#(login)", "avatarUrl": null, "state": "\#(state)"}"#
        }
        if repo == "acme/web", number == 412 {
            return "[\(reviewer("ada-l", "COMMENTED")), \(reviewer("grace-h", "REQUESTED")), \(reviewer(PRSampleSet.prHubLogin, "REQUESTED"))]"
        }
        let first = list == "mine" ? "mona" : PRSampleSet.prHubLogin
        switch review {
        case "none": return "[]"
        case "approved": return "[\(reviewer(first, "APPROVED"))]"
        case "changes_requested": return "[\(reviewer(first, "CHANGES_REQUESTED"))]"
        default: return "[\(reviewer(first, "REQUESTED"))]"
        }
    }

    private var detail: String {
        let isMine = list == "mine"
        let yesterday = Date.now.addingTimeInterval(-86400).ISO8601Format()
        let opened = Date.now.addingTimeInterval(-3 * 86400).ISO8601Format()
        let failing = checks == "failing"
        let comments = comment.map {
            #"[{"id": "sample-comment-\#(number)", "author": {"login": "\#($0.0)", "avatarUrl": null}, "#
                + #""body": "\#($0.1)", "createdAt": "\#(yesterday)"}]"#
        } ?? "[]"
        let said = ["approved": ("APPROVED", "Clear, thanks."),
                    "changes_requested": ("CHANGES_REQUESTED", "Please add a test for a cart restored at launch.")]
        let reviews = yourReview.flatMap { said[$0] }.map {
            #"[{"id": "sample-review-\#(number)", "author": {"login": "\#(PRSampleSet.prHubLogin)", "#
                + #""avatarUrl": null}, "state": "\#($0.0)", "body": "\#($0.1)", "#
                + #""submittedAt": "\#(yesterday)"}]"#
        } ?? "[]"
        return """
        {"id": null, "url": "https://github.com/\(repo)/pull/\(number)", "state": "open", "head": "sample-\(number)",
         "base": "main", "headBranch": "\(author)/sample-\(number)", "createdAt": "\(opened)",
         "author": {"login": "\(author)", "avatarUrl": null},
         "isAuthor": \(isMine), "authorIsBot": \(bot != nil), "requestedBy": \(bot ?? "null"),
         "tickets": \(tickets), "body": "\(body)",
         "additions": \(count("+")), "deletions": \(count("-")), "changedFiles": \(count("diff --git")),
         "reviewDecision": \(decision.map { #""\#($0)""# } ?? "null"),
         "mergeState": "\(merge.uppercased())",
         "reviewers": \(reviewers),
         "viewedFiles": [], "labels": [{"name": "sample", "color": "8250DF"}],
         "checks": [{"name": "test", "state": "\(failing ? "failure" : checks == "pending" ? "pending" : "success")",
                     "url": null, "required": true, "workflow": "CI"},
                    {"name": "lint", "state": "success", "url": null, "required": false, "workflow": "CI"},
                    \(Self.groupedChecks)],
         "comments": {"nodes": \(comments)}, "reviews": {"nodes": \(reviews)}, "reviewThreads": {"nodes": []},
         "pendingReview": \(pendingReview), "title": \(String(reflecting: title))}
        """
    }
}
