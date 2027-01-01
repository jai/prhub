# PRHub: a self-hosted PR Worker

Implemented in [worker/](../worker/). The deployment guide is [deploy/AGENTS.md](../deploy/AGENTS.md).

PRHub is the public PR-review app (bundle ID `com.jaigovindani.prreview`, URL scheme `prhub`). Its backend is `worker/`, the same code as Jai's `pr-viewer` Worker, deployed
into each person's own Cloudflare account and acting on GitHub with their own token. What differs from Jai's Worker:

- **Auth.** The app pairs with a one-time code (below) and then sends its own device secret as the bearer. Jai's
  Worker keeps `APP_TOKEN`, which his app reads from the Pager Worker's `GET /device/pr-viewer-token`. A Worker
  accepts both; an unset `APP_TOKEN` or `HUB_TOKEN` admits nobody.
- **Identity.** `GITHUB_LOGIN` is optional: unset, the Worker reads the token's user (`GET /user`) once per isolate.
- **Features follow the configuration** (`GET /device/config`).
- **Push** goes straight to APNs when the Worker has PRHub's APNs key (`APNS_*`), or to Agent Pager on Jai's instance;
  a self-hosted Worker without the key sends none.

The hosted Worker, which everyone signs in to with GitHub, is the same code with `HOSTED=on`:
[Hosted sign-in](#hosted-sign-in).

Every other route (`/prs`, `/prs/merged`, `/prs/{owner}/{repo}/{n}/…`, `/repos`, `/device/register`, `/device/event`,
`/push-state`, `/events`) takes either bearer. Quick jump and alerts are below.

Request bodies are parsed where they arrive (`worker/src/boundary.ts`); one that is not JSON, or not the route's
shape, answers `400`, and nothing of it is kept. `POST /device/register` takes `{"token": "<APNs token, hex>", "host":
"production" | "sandbox"}` and keeps the token lowercased, with the fingerprint of the bearer that sent it; any other
token (one APNs would refuse on every push) answers `400 {"error": {"code": "validation_error", "message"}}`.
A token registered again belongs to the device that sent it last. Unpairing (`DELETE /device/pair`) and hosted sign-out
(`POST /auth/signout`) remove that device's registrations, so no alert reaches a phone that left. Once per PR index,
on its first tick (hosted: the person's first poll), registrations kept before this rule, and those of devices no
longer paired or signed in, are removed; `/events` records `push_registrations_pruned` with `{removed: [{token, host,
reason}]}`, `token` being its first 8 hex characters and `reason` `unlinked` or `not_live`. A phone still paired
registers again at its next launch or foreground. `POST /device/event` takes an object with a `kind`
(1–64 characters) and, when sent, `changed` as a list of PR ids and `complete` as a boolean; the same `400` otherwise.

## Opening a pull request in PRHub

Another app can open `prhub-pr://open?url=<percent-encoded GitHub URL>`, with exactly one `url` query item. The value
must be an HTTPS `github.com/<owner>/<repo>/pull/<positive number>` URL, with no credentials or port. Its suffix,
query and fragment remain in the handed-off URL; `/files` and `/changes` open the PR's diff, and other suffixes open
its overview. PRHub selects its PRs tab. The current samples stay open when the link arrives during samples. On the Mac
the PR opens in the PRs window that is open, which comes to the front; with none open, PRHub opens one.

Malformed handoffs, non-PR URLs, extra query items and duplicate `url` items do nothing. Settings and setup links keep
their separate routes. A caller should try this custom URL first and, if the system cannot open PRHub, try the original
GitHub URL as an app-only universal link, then open that URL normally in the browser.
PRHub is also in the iPhone and iPad share sheet for a link (the `PRHubShare` extension). Sharing a GitHub PR link to
it, from the GitHub app or Safari, opens PRHub with the same `prhub-pr://open` handoff; any other link shows a short
note and changes nothing.

The dedicated `prhub-pr` scheme is registered by this receiving app version. Older PRHub versions register only
`prhub`, so the caller falls back instead of opening an older app that would ignore the PR route.

## Pairing

### The setup link

`npm run pair -- --worker <url> [--app "<label>"] --config <wrangler config>` (from `worker/`;
`deploy/setup.sh` runs it last) prints:

```
prhub://setup?worker=https%3A%2F%2Fpr-review.alex.workers.dev&code=7KQ2M9XA
```

- `worker`: the Worker's base URL, percent-encoded, `https://<host>` with no path or trailing slash.
- `code`: 8 characters of Crockford base32 (`0-9`, `A-Z` without `I`, `L`, `O`, `U`), shown to people as
  `7KQ2-M9XA`. Single use; expires 30 minutes after it is minted.
- With `qrencode` on the PATH, the same link is printed as a terminal QR code.

The app opens on the link (or a scanned QR code, or the two values pasted), makes a device secret (16–512
characters, kept in the keychain with the URL), and pairs.

### `POST /device/pair`

Auth: `Authorization: Bearer <device secret>`. The secret need not be known yet: pairing makes it known.

```json
{ "code": "7KQ2M9XA" }
```

`code` is matched without regard to case, spaces or hyphens.

`200`:

```json
{ "role": "device", "fingerprint": "<64 lowercase hex>", "label": null }
```

- `fingerprint` is the SHA-256 of the secret's UTF-8 bytes.
- `role: "device"`: this secret is now the Worker's one paired device. Every secret paired before it stops working,
  and every push registration is dropped; the app then calls `POST /device/register` as usual.
- `role: "app"`: this secret is added beside the others (minted with `--app "<label>"`: an iPad, a Mac, a shell
  check). `label` is that label.

Errors, each `{"error": {"code", "message"}}`:

| Status | `code`                 | When                                                                    |
| ------ | ---------------------- | ----------------------------------------------------------------------- |
| 400    | `validation_error`     | `code` is missing or is not 8 characters of the alphabet                |
| 401    | `unauthorized`         | No bearer, or one outside 16–512 characters                             |
| 401    | `pairing_code_invalid` | The code is unknown, already used or expired; one message for all three |

The app does not retry a `401`: it asks for a new code. A paired secret works at once, everywhere.

### `DELETE /device/pair`

Auth: a paired secret. Forgets that secret and its push registrations; `204`. Other paired secrets keep working. The
next request with it answers `401`, on every isolate: a paired secret is checked with the PR index on each request.
`/events` records `unpaired` with `{push_registrations: <count removed>}`. On the hosted Worker it removes the session's
push registrations the same way.

### What it writes

- `npm run pair` puts `pair/<sha256 hex of the code>.json` = `{role, label, created_at, expires_at}` in the Worker's
  R2 bucket (the one bound as `DIFFS`), with `wrangler r2 object put` and the operator's Cloudflare token. Only
  someone who can write the bucket can mint a code. The code itself is never stored.
- `POST /device/pair` spends the code in the PR index Durable Object before reading the record, so a code admits one
  secret even under concurrent requests. It then deletes the record and stores the fingerprint. A guess that matches
  no record spends nothing.

## `GET /device/config`

Auth: a paired secret or `APP_TOKEN`. `Cache-Control: no-store`. The app reads it at launch and on foreground.

```json
{
  "features": {
    "ask_ai": true,
    "key_lines": true,
    "rewrite": true,
    "feedback": false,
    "push": true,
    "webhooks": false
  },
  "login": "alex",
  "orgs": ["acme"],
  "ai": {
    "features": {
      "key_lines": {
        "default": { "model": "claude-sonnet-5-5", "effort": "high" },
        "allowed": [
          {
            "model": "claude-haiku-5-5",
            "label": "Haiku 5.5",
            "efforts": ["low", "medium", "high"]
          },
          {
            "model": "claude-sonnet-5-5",
            "label": "Sonnet 5.5",
            "efforts": ["low", "medium", "high"]
          },
          { "model": "claude-opus-5-5", "label": "Opus 5.5", "efforts": ["low", "medium", "high"] }
        ]
      },
      "rewrite": { "default": { "model": "claude-sonnet-5-5", "effort": "high" }, "allowed": [] },
      "ask": { "default": { "model": "claude-opus-5-5", "effort": "medium" }, "allowed": [] }
    }
  }
}
```

| Field                   | True when                                                                                                                                                                      | The app                                                                                                                                                      |
| ----------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `features.ask_ai`       | `CLAUDE_CODE_OAUTH_TOKEN` and `AGENT`, or `ASK_AGENT_ID`, `ASK_ENVIRONMENT_ID`, `ASK_VAULT_ID`, `ASK_CREDENTIAL_ID` and a key (`ASK_ANTHROPIC_API_KEY` or `ANTHROPIC_API_KEY`) | Shows Ask on a PR and a line                                                                                                                                 |
| `features.key_lines`    | `CLAUDE_CODE_OAUTH_TOKEN` and `AGENT`, or `ANTHROPIC_API_KEY` with `AI_ON_API_KEY=on`                                                                                          | Shows the Key lines panel and capsule                                                                                                                        |
| `features.rewrite`      | `CLAUDE_CODE_OAUTH_TOKEN` and `AGENT`, or `ANTHROPIC_API_KEY` with `AI_ON_API_KEY=on`                                                                                          | Shows Rewrite on the description                                                                                                                             |
| `features.feedback`     | `FEEDBACKKIT_URL`, `FEEDBACKKIT_APP` and `FEEDBACKKIT_TOKEN` ([Feedback](#feedback))                                                                                           | Shows Feedback                                                                                                                                               |
| `features.push`         | direct APNs (`APNS_KEY_ID`, `APNS_TEAM_ID`, `APNS_KEY_P8`, `APNS_BUNDLE_ID`), or Agent Pager (`AGENT_PAGER_URL`, `AGENT_PAGER_PUSH_TOKEN`)                                     | Registers for push; off: syncs on open and foreground only                                                                                                   |
| `features.webhooks`     | `WEBHOOK_SECRET`                                                                                                                                                               | Diagnostics only: updates in seconds rather than about a minute ([Webhook reads](#webhook-reads))                                                            |
| `login`                 | the GitHub login the Worker acts as; `null` if GitHub could not be asked                                                                                                       | "Your PRs", and whose review a row shows                                                                                                                     |
| `orgs`                  | `GITHUB_ORGS`, comma-separated; absent when unset                                                                                                                              | The PR filter's default selection                                                                                                                            |
| `ai.features.<feature>` | one entry per AI feature that is on (`key_lines`, `rewrite`, `ask`); `ai` is absent when none is                                                                               | The model picker: `default` is what runs when the app sends no choice; `allowed` is every model and effort it may send ([AI model choice](#ai-model-choice)) |
| `ai_key_required`       | `true` when a signed-in hosted account needs its own Anthropic key to use AI and has no subscription available. Omitted otherwise                                              | Shows how to add the key in Settings                                                                                                                         |
| `limits`                | always: each limit in force on this Worker, by name, in the unit its name ends with; `null` is off ([Limits](#limits))                                                         | Explains a `429 limit_reached`                                                                                                                               |
| `feedback_direct`       | `{url}`: FeedbackKit's root, when `FEEDBACKKIT_APP_KEY` and `FEEDBACKKIT_PUBLIC_URL` are set too ([Feedback](#feedback))                                                       | Sends feedback to FeedbackKit itself with a token from `POST /feedback/token`                                                                                |
| `app_latest`            | the newest PRHub build each TestFlight group can install, `{internal?, public?}`, each `{version, build}`; absent when it could not be read ([App updates](#app-updates))      | Update available, when its group's build is newer than the running one                                                                                       |
| `metrickit`             | `true` when `METRICKIT=on`, or on the hosted Worker the person's login is in `METRICKIT_LOGINS`; absent otherwise ([MetricKit reports](#metrickit-reports))                    | Sends each MetricKit payload to `POST /device/metrics`                                                                                                       |

The example leaves out `limits`; [`device-config.json`](../PRKit/Tests/PRContractFixtures/Fixtures/device-config.json) and
[`device-config-hosted.json`](../PRKit/Tests/PRContractFixtures/Fixtures/device-config-hosted.json) show it for each mode. In the example, `rewrite`
and `ask` are shortened: each lists the same `allowed` entries as `key_lines`. A key the app
does not know is ignored; a feature the Worker does not send is off. Routes for a feature that is off
answer `404 {"error": "<feature> is not set up on this Worker."}`. Answers: `200` · `401`.

## MetricKit reports

For measuring what PRHub costs a phone in energy over days. Off unless the Worker's operator turns it on for
themselves: `METRICKIT=on` on a self-hosted Worker, `METRICKIT_LOGINS` (GitHub logins, comma-separated) on the hosted
one. `GET /device/config` then says `"metrickit": true`, and the app sends each payload iOS hands it
(`MXMetricPayload`, about once a day, and each `MXDiagnosticPayload`), and the ones iOS still holds at launch.

### `POST /device/metrics`

Auth: a paired or session secret. Body, at most 2 MB:

```json
{
  "kind": "metric",
  "payload": "<MetricKit's jsonRepresentation(), as a string>",
  "build": "301",
  "os": "iPhone OS 27.2 (24C101)",
  "device": "iPhone13,3"
}
```

`kind` is `metric` or `diagnostic`. The Worker keeps it in R2 at `metrickit/<day>/<kind>-<hash>.json` (on the hosted
Worker under `users/<user id>/`, so Delete account removes it), `<day>` being the UTC day of the payload's
`timeStampEnd` (else `timeStampBegin`, else today), `<hash>` the first 16 hex digits of the payload's SHA-256: a payload
sent twice is one object. The object is `{kind, day, received_at, build, os, device, payload}`, `payload` parsed.
Answers: `204` · `400 validation_error` · `404` when it is off for this person.

Agents read them with Cloudflare's R2 API: list
`GET /accounts/<account>/r2/buckets/<bucket>/objects?prefix=users/<user id>/metrickit/<day>/`, then get each key.

## App updates

`app_latest` comes from `app-latest.json` on this repo's branch `ci/app-latest`
(`https://raw.githubusercontent.com/jai/prhub/ci/app-latest/app-latest.json`). Every hour
`.github/workflows/notify-update-available.yml` runs `release/app-latest.mjs`, which asks App Store Connect for PRHub's
processed, unexpired builds and writes the file when it changed: `internal` is the newest build internal testers can
install, `public` the newest the Public group can (after Beta App Review), and `publicPending`, `{version, build, state}`,
the newest build external testers still wait for, with its TestFlight external state (the Worker ignores it). Never edit
it by hand.

- The Worker keeps it 10 minutes per isolate and waits at most 1.5 s for it (`worker/src/app-latest.ts`). A failed
  read answers the last one, or leaves `app_latest` out. `APP_LATEST_URL` reads another file (a fork's app); `off` leaves
  it out.
- The app (`PRHubUpdate`) compares its group's build with its own `CFBundleShortVersionString` and `CFBundleVersion`:
  a build with `PRHUB_INTERNAL_TESTFLIGHT` with `internal`, any other with `public`. A newer one shows "Update available: PRHub <version> (<build>)": **Update** opens
  TestFlight on PRHub, **Later** skips that build. Checked at launch and on return to the front, at most hourly; never
  in a Debug build.

## Feedback

Requests for changes to the app, from the app (FeatureKit). The Worker keeps none: with `FEEDBACKKIT_URL`,
`FEEDBACKKIT_APP` and `FEEDBACKKIT_TOKEN` it forwards `/feedback` to the FeedbackKit Worker as its app and the person
it acts for. That Worker gives the person a coding chat or a public issue ([jai/feedbackkit `docs/worker.md`](https://github.com/jai/feedbackkit/blob/main/docs/worker.md)). Without
the three, the routes answer `404`.

App routes (app auth):

| Route                  | Body                                   | Answer                                                                      |
| ---------------------- | -------------------------------------- | --------------------------------------------------------------------------- |
| `GET /feedback`        |                                        | `{threads: [{id, title, createdAt}], builderOnline, notice?}`, newest first |
| `POST /feedback`       | `{text, build?, images?, client_ref?}` | the new chat                                                                |
| `GET /feedback/{id}`   |                                        | the chat; `404` none                                                        |
| `POST /feedback/{id}`  | as above                               | the chat, with the message added                                            |
| `PATCH /feedback/{id}` | `{title}`                              | the chat, renamed as the person's (Rename…): no agent's title replaces it   |

- A chat: `{id, messages: [{id, role: "you" \| "agent", text, anchor: null, images, status?}], isWorking, activity, problem,
  costCents: null, model: null, effort: null, builderOnline, thread}`. `thread` is `{host, id}`, the agent's Agents
  thread, once the runner has found it.
- A sender's message carries its persisted `status`: `pending`, `delivering`, `delivered` or `failed`. An agent's
  message has none. A delivery stuck for 15 minutes can set the chat's `problem`, but its message remains
  `delivering` until the runner reports what happened. A host uses confirmed `delivered` states before switching
  Feedback to the coding thread's own conversation, so a queued legacy message never disappears on handoff.
- `text` at most 8,000 characters; `images` up to four JPEG or PNG `{media_type, data}` of at most 1.5 MB decoded.
  Neither: `400`. A repeat `client_ref` keeps the message once.
- `isWorking` from a send until the agent's turn ends; `problem` says why the last message was not passed on.
  `builderOnline`: the runner polled in the last 90 seconds and said its Mac answers. `notice`, when sending opens a public issue, says so;
  the app shows it above a new chat.

**Direct.** With `FEEDBACKKIT_APP_KEY` (a secret: this app's key in FeedbackKit's `APP_KEYS`) and
`FEEDBACKKIT_PUBLIC_URL` (FeedbackKit's `https` root) as well, the app talks to FeedbackKit itself, on its `/v2` routes,
and the routes above stay as the fallback. FeedbackKit's live chat draws a sent screenshot only this way. On this path
the phone also registers its APNs token with FeedbackKit (`POST /v2/devices`, removed at sign-out), which pushes a
chat's answers and questions itself; a tap on one opens Feedback on the chat it names (`feedbackkit.chat`).

**Badge.** The phone's Feedback tab and the Mac toolbar's Feedback button carry the count of chats whose agent asked a
question with no answer yet: FeedbackKit's `needsAttentionCount`, from the list's rows (`agent.state` `needs_you` with
`asks`), on either path and with no route of its own. The list is read at launch, at each foreground and every
5 minutes, and a feedback chat's push in front or tapped counts at once.

| Route                  | Body | Answer                                                         |
| ---------------------- | ---- | -------------------------------------------------------------- |
| `POST /feedback/token` |      | `{token, expires_at, url}`; `404` while the direct path is off |

- `token`: a JWT, HS256 over `FEEDBACKKIT_APP_KEY`, with `iss` `FEEDBACKKIT_APP`, `sub` the GitHub login this Worker
  acts for, `aud` `feedbackkit`, and `iat`/`exp` 15 minutes apart ([jai/feedbackkit `docs/api.md`, "Tokens"](https://github.com/jai/feedbackkit/blob/main/docs/api.md#tokens)).
  `expires_at` is ISO 8601; `url` is FeedbackKit's root, before `/v2`. Never cached (`Cache-Control: no-store`).
- `GET /device/config` names the root as `feedback_direct: {url}` while the direct path is on; absent, the app uses the
  routes above.

## Rows and details

`GET /prs` rows and `GET /prs/{owner}/{repo}/{n}/detail` speak the words in `worker/src/vocab.ts`, the same sets
the Pager Worker uses for threads. Examples, written by `worker/test/integration/node/contract.test.ts` from the real builders and
checked on every run: [`row.json`](../PRKit/Tests/PRContractFixtures/Fixtures/row.json), [`bot-row.json`](../PRKit/Tests/PRContractFixtures/Fixtures/bot-row.json) (a bot's PR), [`merged-row.json`](../PRKit/Tests/PRContractFixtures/Fixtures/merged-row.json),
[`detail.json`](../PRKit/Tests/PRContractFixtures/Fixtures/detail.json), [`device-config.json`](../PRKit/Tests/PRContractFixtures/Fixtures/device-config.json),
[`alert.json`](../PRKit/Tests/PRContractFixtures/Fixtures/alert.json) (an alert's payload).

- A row's `status.list` is `review`, `reviewed` or `mine` on `GET /prs`, and `merged` on `GET /prs/merged`.
  `requestedAt` (when review was last asked of the user himself, null for a team's request) and `reviewDueAt` are on
  `review` rows alone, `mergedAt` on `merged` rows alone. A stored status that no longer parses is
  served as `status: null`.
- `GET …/detail`, `…/diff`, `…/file`, `…/labels`, `…/reviewers`, `…/key-lines` and `…/rewrite` answer with `Server-Timing: github;desc="github calls";dur=<n>`,
  the GitHub calls that request made (`0` when R2 answered), so a client can measure its share of the token's hour.
- An open row's `status.requestedBy` is its detail's `requestedBy` (below), only on a bot's PR with someone behind
  it: the list leads with that person. With it, `status.agent` is `{name, avatarUrl}` of the agent Linear delegated
  the ticket to, absent when the ticket has no delegate. Both are absent on a person's PR, on a bot's with no one
  behind it, and on a merged row.
- An open row's `status.draft` says whether the PR is a draft. A row stored before it was kept has none: not known
  until the PR is read again.
- A detail's `merge` (`clean`, `behind`, `blocked`, `conflicting`, `unstable`, `unknown`) and `review` (`approved`,
  `changes_requested`, `required`, `none`) are worked out as the row's are, so the two never disagree: a conflict wins
  over a merge state that lags, and a draft is `blocked`. `mergeState` (GitHub's raw value) and `reviewDecision` stay
  for app builds that read them; new code reads `merge` and `review`. A detail stored before these fields existed lacks
  them until its PR is read again.
- A detail's `createdAt` is when the PR was opened, as a draft or not (GitHub's `createdAt`). A detail stored before
  it was read has none until its PR is read again. When a draft was marked ready for review is not read.
- A detail's `checks` hold each check once: a check run again (a rerun, or a run per PR event) is its latest run, and
  the same name in two workflows is two checks. Each has `name`, `state` (`success`, `failure`, `pending`, `skipped`),
  `url`, `required` and `workflow`: the Actions workflow that ran it, or `null` for a commit status or an app's check.
  The app tells same-named checks apart by `workflow` and groups a job's matrix legs (`name (leg)`) within one.
- A detail's `tickets` are the Linear issues its title names in brackets (`[ENG-1686] [CORE-12]`, `[ENG-1, CORE-2]`),
  then those its branch name names (`eng-1686-retry`, `alex/core-12`), then those its description links as Linear
  does (a magic word such as `Fixes`, `Closes` or `Part of` before keys or issue URLs, or a `linear.app/…/issue/KEY`
  URL), each once, in a list ticket's shape: `key`, `url`, `title`, `state`, `state_type`, `state_color`, `assignee`
  (the name of the person Linear assigns it to, null for no one), `assignee_avatar` (their picture in Linear, else
  null), `delegate` (the name of the agent Linear delegates it to, else null), `delegate_avatar` (its picture in
  Linear, else null), `labels` (the issue's label names in Linear, empty when none), `found`. With
  `LINEAR_API_KEY` the Worker asks Linear when it reads the PR: a title's key Linear has no issue for is
  `found: false`, and a key only the branch or description names shows only once Linear has it. Without the key, or
  when Linear does not answer, `found` is null and only the title's keys show.
  On the hosted Worker the key is the account's own (`account.linear_key` in `/device/config`): until it connects
  Linear, the app draws such a key as "Connect Linear to see this ticket", which opens Settings. A ticket stored
  before `assignee`, `delegate`, their pictures or `labels` were sent reads as null (or empty `labels`) until Linear
  is asked again.
- A `GET /prs` row's `tickets` are every ticket its title names that Linear has (`found: true`), in the title's order;
  with none from the title, the first its branch or description names that Linear has; in the same shape. Its
  `ticket` is the first of them, for an app older than `tickets`. Empty and null without a Linear connection or while Linear does not answer. Hosted accounts use their own key only. The index
  keeps Linear's answer for each key and asks again after an hour; each minute's tick asks again about the held rows'
  keys that are older (50 at most), and a PR whose ticket changed is read again. Merged rows have no `ticket` or `tickets`.
- A `GET /prs` row's `askChatAt` (ISO-8601 string, omitted when absent) records the latest Ask AI activity on that PR
  once the viewer has sent at least one Ask message. Kept in `PrIndex`'s SQLite (`ask_chat_activity`), updated live on
  `POST …/ask` and backfilled/reconciled from bounded R2 `ask/` listing metadata without per-PR R2 reads on list
  refresh.

- `author.name` is the name on a user's profile. `authorIsBot` is true for a GitHub App, a `[bot]` login or an account
  `BOT_AUTHORS` names, and for an agent's PR: one whose Linear ticket is delegated to an agent (`delegate`) and has an
  assignee, opened by neither the viewer nor an account whose profile name is the assignee's. On a bot's PR,
  `requestedBy` is the human it was opened for, first found: a "Requested by" line in its body (`@login` or a name),
  its first Linear ticket's assignee (`login` null, `avatarUrl` Linear's), a `Co-authored-by` trailer on its last 20
  commits that is no coding agent, else its first assignee that is no bot. It is `{login, name, avatarUrl, source}`,
  `source` being `body`, `linear`, `co_author` or `assignee`, and null on a person's own PR or when nothing is
  recorded.

- A detail's `pendingReview` is the review the viewer has started on GitHub and not sent, from the app or on
  github.com, or `null` without one: `{id, body, comments}`. GitHub shows such a review to its author alone, so it is
  read, and written, only with the person's own token (`GITHUB_TOKEN`, or the hosted account's), never with
  `GITHUB_READ_TOKEN` or the read App. Each of `comments` (the first 100) is
  `{id, path, line, side, body, createdAt, outdated, thread, file}`:
  - `line` is null where GitHub has none: a comment on a whole file (`file: true`), or on a line the diff no longer has
    (`outdated: true`).
  - `side` (`LEFT` or `RIGHT`) is its thread's side: GitHub keeps none on the comment. It is `RIGHT` when the thread is
    not among the PR's last 100 or the comment not among its thread's first 30.
  - `thread` is the id of the posted thread it replies to, and `null` for a comment that starts a thread.
- What is not sent yet is nowhere else in the detail: `reviews.nodes` leaves the unsent review out, and
  `reviewThreads.nodes` leaves out a thread whose comments are all unsent and each unsent reply to a posted thread. A
  detail stored before `pendingReview` existed lacks it until its PR is read again, which the index does once for
  every row it holds.

### `GET /prs/{owner}/{repo}/{n}/file`

`GET /prs/{owner}/{repo}/{n}/file?path=<path>&head=<sha>` answers one file's text at the PR's head commit, its bytes
as GitHub has them, as `text/plain; charset=utf-8`. GitHub's diff shows three unchanged lines around each change; the
app reads the file when the reader expands the rest, and unchanged lines are the same on both sides.

- `path` is the file's path in the repo, at most 1,024 characters, with no leading `/`, no empty, `.` or `..` segment
  and no control character. `head` is the full 40-character commit. Anything else is `400 validation_error`, and
  GitHub is not asked.
- `head` must be the PR's head: the one the person's index holds or, for a PR on none of their lists or a head the
  index has not caught up with, the one GitHub's `GET /repos/{repo}/pulls/{n}` answers now (one more call). Any other
  commit is `409 head_moved`: read the PR again and ask at its new head.
- The file is read with the token the diff is read with (`GET /repos/{repo}/contents/{path}?ref={head}`, raw), and kept
  in R2 at `{owner}/{repo}/{n}/{head}/file/{sha256 of path, hex}`, under `users/<id>/` on the hosted Worker. A copy is
  good for ever, as a file at a commit never changes: a repeat read asks GitHub nothing, head check included, and
  nobody is served from another person's copy. Copies go with the PR's diffs
  (`closed_pull_request_retention_days`, `DELETE /account`).

| Status | `error.code`       | When                                                                                                                   |
| ------ | ------------------ | ---------------------------------------------------------------------------------------------------------------------- |
| `400`  | `validation_error` | A `path` or `head` as above                                                                                            |
| `404`  | `not_found`        | GitHub has no such PR, or nothing at that path at that commit, or what is there is no file: a directory or a submodule |
| `409`  | `head_moved`       | `head` is not the PR's head commit                                                                                     |
| `413`  | `too_large`        | The file is over 1 MB (1,048,576 bytes)                                                                                |
| `415`  | `binary_file`      | A NUL byte in the file's first 8 KB: it is not text                                                                    |

Errors are `{"error": {"code", "message"}}`. Any other answer of GitHub's (a `403`, a `429` while its rate limit asks
for a wait, a `5xx`) is passed on as the diff route passes it. A refused or failed read keeps nothing. An older Worker
answers `404` with no JSON body.

### `GET /prs/{owner}/{repo}/{n}/labels`

The labels the PR's repo has, for the app to choose from, and whether the person may change the PR's:

```json
{
  "labels": [{ "name": "bug", "color": "d73a4a", "description": "Something isn't working" }],
  "canEdit": true
}
```

- `labels` is every label of the repo (`GET /repos/{repo}/labels?per_page=100`, page after page), sorted by name
  whatever its case, each with `name`, `color` (six hex digits, as a detail's `labels` have it) and `description`
  (`null` for none). A repo with more than 500 is served its first 500 as GitHub lists them. They are read with the
  token the diff is read with. The labels on the PR itself are the detail's `labels`.
- `canEdit` is GitHub's `viewerCanLabel` on the pull request ("Indicates if the viewer can edit labels for this
  object"), asked as the person, never as a read token's account. `false`: show the labels and offer no change.
- Nothing is kept: each request asks GitHub (one call per 100 labels and one for `canEdit`), and the answer is
  `Cache-Control: no-store`.

`404` with `{"error": {"code": "not_found", "message"}}` when GitHub has no such PR or repo for the person, and `502
github_unavailable` when `canEdit` could not be asked. Any other answer of GitHub's to the label read (a `403`, a `429`
while its rate limit asks for a wait, a `5xx`) is passed on as the file route passes it. An older Worker answers `404`
with no JSON body. The labels are changed with `label_add` and `label_remove` below.

### `GET /prs/{owner}/{repo}/{n}/reviewers`

Suggested people and teams that can be requested to review this PR, and whether the viewer may edit its reviewers:

```json
{
  "reviewers": [
    {
      "login": "alice",
      "name": "Alice Nguyen",
      "avatarUrl": "https://…",
      "team": false,
      "recent": true
    },
    { "login": "core-team", "name": "Core Team", "avatarUrl": null, "team": true, "recent": false }
  ],
  "canEdit": true
}
```

- Optional `?q=<query>` filters assignable users server-side via GraphQL `assignableUsers(first: 100, query: $query)`
  and filters repo teams by name or slug. A leading `@` is stripped.
- Recent reviewers from the repo's last 15 open/merged PRs are ranked first (`recent: true`), followed by other
  assignable users alphabetically, then repo teams (`GET /repos/{repo}/teams?per_page=100`, best-effort: `403`/`404`
  returns no teams). The PR author is excluded.
- `canEdit` is `true` when the viewer authored the PR (`viewerDidAuthor`) or holds `TRIAGE`, `WRITE`, `MAINTAIN`, or
  `ADMIN` permission on the repository.
- Nothing is kept: answered with `Cache-Control: no-store`. `404 not_found` when GitHub has no such repo/PR;
  `502 github_unavailable` when GraphQL fails. Reviewers are added and removed with `reviewer_add` and `reviewer_remove`.

### `POST /prs/{owner}/{repo}/{n}/approval-event`

The hosted app sends one JSON string per approval step only with **Share review diagnostics** enabled
for this account on this device. It defaults to off and is independent of anonymous usage.
The app sets `X-PRHub-Review-Diagnostics` to the opted-in GitHub user ID on each diagnostic or write request.
The Worker requires a match with the authenticated user ID and returns 404 for events without a match.

The allowed steps are `open`, `submit`, `success`, `failure` and `dismiss` (closed without submitting).
The Worker logs `approval_event` with the authenticated user ID, repository (including private repos),
PR number and step. It responds with 204 and makes no GitHub request. Invalid steps return 400.
Diagnostics use the per-minute writes limit in a separate bucket and return 429 when it is reached.

With the same opt-in, the write route logs `approval_write` with the authenticated user ID, repo, PR number
and HTTP status for `review` and `pending_submit` with `APPROVE`. Without a match, writes proceed without
that log. Both events stay in Cloudflare logs for up to 7 days and contain no review text, titles or bodies.

### `POST /prs/{owner}/{repo}/{n}/write`

One write as the person, with their own token: `{"kind": …, "client_ref"?: …}` and the kind's own fields. It answers
the PR's detail as GitHub has it after the write (the shape of `GET …/detail`), `400` for a body that is no write, and
otherwise GitHub's status with `{"error": "…"}` in GitHub's own words where it gave some. A copy with the same
`client_ref` answers as the first did and posts nothing twice ([Limits](#limits) count it once).
Every write logs `write_result` with its kind, status, outcome and times, and no verdict, account or text
([worker/README.md](../worker/README.md#logs)).

| `kind`            | Fields                                                                                                        | What it does                                                                                                             |
| ----------------- | ------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------ |
| `comment`         | `body`                                                                                                        | A comment on the PR                                                                                                      |
| `review`          | `event` (`APPROVE`, `REQUEST_CHANGES`, `COMMENT`), `body`, `commit`, `comments?` (`{path, line, side, body}`) | A whole review in one post. An approval needs no words                                                                   |
| `line`            | `body`, `commit`, `path`, `line`, `side`                                                                      | One comment on a line, posted at once                                                                                    |
| `reply`           | `thread`, `body`                                                                                              | A reply to a thread, posted at once                                                                                      |
| `resolve`         | `thread`, `resolved`                                                                                          | Resolves a thread, or opens it again                                                                                     |
| `viewed`          | `pullRequest` (the detail's `id`), `path`, `viewed`                                                           | Marks a file viewed, or not                                                                                              |
| `update_branch`   | `commit`                                                                                                      | Updates the branch from its base, if the head is still `commit`                                                          |
| `remove_request`  |                                                                                                               | Takes the person off the requested reviewers                                                                             |
| `checkbox`        | `index`, `checked`, `task?`                                                                                   | Ticks one task in the description, read from GitHub now                                                                  |
| `edit_body`       | `body`, `base?`                                                                                               | Replaces the description; `409` when it is no longer `base`                                                              |
| `merge`           | `method` (`merge`, `squash`, `rebase`), `commit`                                                              | Merges, if the head is still `commit`                                                                                    |
| `label_add`       | `name`                                                                                                        | Puts one of the repo's labels on the PR                                                                                  |
| `label_remove`    | `name`                                                                                                        | Takes a label off the PR. One that is not on it counts as done                                                           |
| `reviewer_add`    | `reviewer`, `team?`                                                                                           | Requests review from a user login (or team slug when `team: true`), including re-requesting someone who already reviewed |
| `reviewer_remove` | `reviewer`, `team?`                                                                                           | Removes a pending review request for a user login (or team slug when `team: true`)                                       |
| `pending_add`     | `pullRequest` (the detail's `id`), `path`, `body`, and `line` with `side`, or `file: true`                    | Adds a comment to the unsent review, and starts that review when there is none                                           |
| `pending_reply`   | `thread`, `body`                                                                                              | A reply to a posted thread that waits in the unsent review, started when there is none                                   |
| `pending_edit`    | `comment`, `body`                                                                                             | Changes the words of a comment in the unsent review                                                                      |
| `pending_delete`  | `comment`                                                                                                     | Deletes a comment in the unsent review                                                                                   |
| `pending_submit`  | `event`, `body?`                                                                                              | Sends the unsent review. With none started, posts a review of these words alone                                          |
| `pending_discard` |                                                                                                               | Deletes the unsent review and its comments. None there counts as done                                                    |

**Labels.** `name` is trimmed, and must then be 1 to 200 characters with no control character, else `400`. GitHub's
own limit is 50; the Worker takes more because an emoji may be sent by its shortcode (`:rocket:`), and GitHub decides.

- `label_add` adds only a label the repo already has. GitHub's own call (`POST /repos/{repo}/issues/{n}/labels`)
  makes a label that does not exist, for anyone who can push. So the Worker asks the repo for the label first
  (`GET /repos/{repo}/labels/{name}`, which finds a name whatever its case) and sends the repo's own spelling. A name
  the repo has not got is refused with `422` (`This repo has no label named "…".`), and nothing is posted.
- `label_remove` is `DELETE /repos/{repo}/issues/{n}/labels/{name}`. GitHub's `404` "Label does not exist" (the label
  is already off the PR) counts as done; any other `404` is a PR it has not got.
- Someone who may not label the PR (`canEdit` false on `GET …/labels`) is refused by GitHub with `403`, in its words.
- The answer's detail carries the PR's `labels` after the write, up to 50 of them.
- Ask's `github_act` supports both `label_add` and `label_remove`, using the reviewer's own GitHub permissions.

**Reviewers.** `reviewer` is trimmed with any leading `@` stripped, and must be a valid GitHub login (or team slug /
`org/slug` when `team: true`), else `400`.

- `reviewer_add` calls `POST /repos/{repo}/pulls/{n}/requested_reviewers` with `{reviewers: [reviewer]}` or
  `{team_reviewers: [slug]}`. Re-requesting someone who already reviewed works the same way.
- `reviewer_remove` calls `DELETE /repos/{repo}/pulls/{n}/requested_reviewers` with `{reviewers: [reviewer]}` or
  `{team_reviewers: [slug]}`.
- After any write succeeds, the Worker updates or drops the PR's cached row in `PrIndex` immediately from the fresh
  detail read (so removing yourself as reviewer immediately updates `GET /prs` without waiting for the background alarm).
- Detail `reviewers[]` entries include `teamSlug` on pending team reviewers so the app can remove them via `team: true`.

**The unsent review** (the detail's `pendingReview`) is GitHub's own pending review, one per person and PR, so the app,
github.com and every device hold the same one. The `pending_` kinds are GraphQL mutations as the person:

- `pending_add` is `addPullRequestReviewThread` with the PR's id and no review id. A comment on a whole file sends
  `file: true` and neither `line` nor `side`. GitHub answers no thread, and no error, for a line outside the diff's
  hunks (an unchanged line of a changed file among them) or a file not in the diff: that is refused with `422`.
- `pending_reply` finds the unsent review first, and starts an empty one when there is none, because a reply that
  names no review may be posted at once.
- `pending_edit` and `pending_delete` are `updatePullRequestReviewComment` and `deletePullRequestReviewComment`, and
  act only on a comment in the person's unsent review on this PR: the Worker reads that review first. Any other
  comment (one already sent, another PR's, one deleted since, or one past the review's first 100, which is as many as
  the detail lists) is refused with `409` ("That comment is no longer in your unsent review. Refresh the PR.") and
  nothing is sent to GitHub. A copy of a delete that GitHub already took answers that `409` too.
- `pending_submit` is `submitPullRequestReview`. An empty `body` is not sent, so GitHub is not told to replace words
  the review already has. There is no write for the words alone: GitHub refuses to empty an unsent review's words.
- A refusal says why in GitHub's words (`422`; `403` where it says the person may not; `404` for a PR or comment it
  has not got): "Could not edit a review with a missing body.", for one.

**A `review` while one is unsent.** GitHub takes one unsent review per person and PR, and refuses a second with `422`
("User can only have one pending review per pull request"). The Worker then joins the two: it adds each of the
review's `comments` to the unsent review, and sends that review with this one's `event` and `body`. Everything already
in the unsent review is sent with it. If a step fails, the answer is that step's refusal in GitHub's words and the
review is not sent: the comments added before it stay in the unsent review (the detail's `pendingReview` shows them),
and a copy sent again does not add a comment the unsent review already holds at that path and line with those words.

### `POST /prs/states`

The threads hub's read of any PRs' state, with `HUB_TOKEN` as a bearer token: `{"refs": ["owner/repo#7", …]}`, 1 to
20 refs. On the hosted Worker, the route uses the existing service delegation and reads with its configured account's
GitHub grant. It answers `{"states": {"owner/repo#7": {…} | null}, "unanswered": […]}`: null for a PR GitHub has not got,
and `unanswered` for one GitHub would not answer for. A state holds `title`, `state`, `checks`, `merge`, `review`,
`author`, `author_name`, `created_at`, `jai_review`, `jai_reviewed_at`, `jai_review_requested` and `review_due_at`.
`review_due_at` is when Jai's review is due by the SLA (`REVIEW_SLA_*`), ISO 8601 in UTC (`2026-11-09T03:00:00Z`), the
same time as a review row's `reviewDueAt`. It is null unless `jai_review_requested` is true, when only a team was
asked, and when the SLA is unset.

Two optional fields describe the people on a returned PR. Both preserve the existing caller's GitHub visibility.

- `author_type` is the GitHub GraphQL actor type as a string, such as `Bot` or `User`. The existing `author` login
  keeps GitHub's spelling. A client can identify a bot with `author_type === "Bot"`.
- `assignees` is a list of GitHub login strings with their original spelling. The Worker requests up to 20 in one
  page and returns the list only when GitHub confirms the page is complete. `[]` means GitHub confirmed no assignees.

Either field may be omitted on legacy responses or when GitHub leaves it unknown. A partial response that affects
the field, a truncated assignee connection, or a missing or null field leaves it unknown. For example, a bot with
known assignees includes `{"author":"BuildAgent","author_type":"Bot","assignees":["DevOne"]}`. A user with no
assignees includes `{"author":"KnownUser","author_type":"User","assignees":[]}`. A legacy response may include
only `{"author":"BuildAgent"}` among those fields. Clients can keep reading the existing fields and should treat
absent or null metadata as unknown.

The Worker reads this metadata from GitHub alongside the state, without a separate request or a result cache.
An error reading the metadata can leave the rest of the PR state available. `updated_at` is GitHub's PR modification
time. Clients refresh by requesting the same refs again.

The PR index reads them, with its own cache of `.policy.yml` texts and team and org memberships, so a repeat from any
isolate is a cache hit or a free `304`. Each answer's `Server-Timing: github;desc="github calls";dur=<n>` counts the
GitHub calls it made (GraphQL and `304`s included). While the token's hour is below its reserve it answers `502`
rather than spend the rest. A `502` says why as `{"error": {"code", "message"}, "reason"}`, `code` being `github_rate_limited`,
`github_unavailable` (GitHub's own 5xx), `github_failed` (any other refusal) or `signed_out`. An answer that arrives cut off
is asked again one PR at a time.

## Configuration

Required: `GITHUB_TOKEN` (secret), and the `DIFFS` R2 bucket, `PR_INDEX` and `AI_JOBS` Durable Objects and the
one-minute cron, as `deploy/wrangler.template.jsonc` binds them. Everything else is optional; an empty
var reads as unset.

| Name                                                                                              | Kind              | Value                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                  |
| ------------------------------------------------------------------------------------------------- | ----------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `GITHUB_TOKEN`                                                                                    | secret            | The person's PAT: classic with `repo`, or fine-grained (permissions in [deploy/AGENTS.md](../deploy/AGENTS.md))                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        |
| `GITHUB_LOGIN`                                                                                    | var               | Their login; unset reads it from the token. The searches name it, not `@me`, so they stay this person's with `GITHUB_READ_TOKEN` set. Set it beside that token: unset, each isolate spends a `GITHUB_TOKEN` call reading it                                                                                                                                                                                                                                                                                                                                                                                                                            |
| `GITHUB_READ_TOKEN`                                                                               | secret            | A second account's PAT that makes the reads (searches, PR reads, diffs, files, `.policy.yml` and team checks), so they cost that account's rate limit. Writes, and the reads that ask about the viewer (viewed files, draft reviews, what they may resolve, the repo list), stay on `GITHUB_TOKEN`. The account needs read access to every repo the Worker lists. Ignored when `HOSTED=on`                                                                                                                                                                                                                                                             |
| `GITHUB_READ_APP_ID`, `GITHUB_READ_APP_KEY`                                                       | var, secret       | A GitHub App whose installation tokens make the PR index's reads (searches, PR reads, checks, `.policy.yml`), one token per installation, kept until five minutes before its hour ends, so they cost each installation's rate limit. Each read goes once per installation for the PRs its account owns, and the answers merge. Owners without an installation on all their repos, writes and the viewer's own reads go as with `GITHUB_READ_TOKEN` unset (or set). The App needs read access to contents, pull requests, issues, checks, actions, statuses and metadata. The key is PKCS#8 (`openssl pkcs8 -topk8 -nocrypt`). Ignored when `HOSTED=on` |
| `GITHUB_ORGS`                                                                                     | var               | Default filter for the app, and the owners `GET /repos` lists                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                          |
| `APP_LATEST_URL`                                                                                  | var               | Where `app_latest` is read ([App updates](#app-updates)); unset: PRHub's own, `off`: none                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              |
| `PR_ALERTS`                                                                                       | var               | Visible alerts: `review_requested`, `approved`, `changes_requested`, comma-separated, or `off`. Unset: `review_requested`                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              |
| `ANTHROPIC_API_KEY`                                                                               | secret            | Key lines, rewrites; Ask's key when `ASK_ANTHROPIC_API_KEY` is unset                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   |
| `AI_ON_API_KEY`                                                                                   | var               | `on`: key lines, rewrites and Ask may run on an API key (the Worker's or a hosted person's). Unset or anything else: on the subscription alone, and an API key turns no AI on                                                                                                                                                                                                                                                                                                                                                                                                                                                                          |
| `CLAUDE_CODE_OAUTH_TOKEN`                                                                         | secret            | A Claude subscription token (`claude setup-token`), or several tokens separated by commas. With `AGENT` bound, it serves key lines, rewrites and Ask ([AI on a subscription](#ai-on-a-subscription)). In hosted mode, only the service user can use it while they have no enabled API key. A self-hosted Worker prefers the subscription when both paths are configured. If one subscription cannot run, the Worker tries the next configured subscription                                                                                                                                                                                             |
| `AGENT`                                                                                           | container binding | `AgentContainer`, the Agent SDK container built from `agent/Dockerfile`                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                |
| `SERVICE_USER_ID`                                                                                 | secret            | Hosted only: numeric GitHub user ID allowed to use service delegation and the shared Claude subscription. Unset or invalid configuration disables shared access                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        |
| `METRICKIT`                                                                                       | var               | `on`: the phone sends its MetricKit reports ([MetricKit reports](#metrickit-reports)). Unset: off                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                      |
| `METRICKIT_LOGINS`                                                                                | var               | Hosted only: the GitHub logins, comma-separated, whose phones send MetricKit reports. Unset: nobody's                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                  |
| `ASK_AGENT_ID`, `ASK_ENVIRONMENT_ID`, `ASK_VAULT_ID`, `ASK_CREDENTIAL_ID`                         | var               | From `npm run ask-agent`                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                               |
| `ASK_GITHUB_TOKEN`                                                                                | secret            | A read-only PAT for Ask's agent; unset, it gets `GITHUB_READ_TOKEN`, else `GITHUB_TOKEN`. On a subscription, only it or the Ask App lets the agent clone other repos and read GitHub's API                                                                                                                                                                                                                                                                                                                                                                                                                                                             |
| `ASK_GITHUB_APP_ID`, `ASK_GITHUB_APP_KEY`                                                         | secret            | A GitHub App that mints a read-only token per question; wins over the PATs. The key is PKCS#8 (`BEGIN PRIVATE KEY`); GitHub's download is PKCS#1, so pipe it through `openssl pkcs8 -topk8 -nocrypt`                                                                                                                                                                                                                                                                                                                                                                                                                                                   |
| `AI_MODELS_ALLOWED`                                                                               | var               | Models the app may pick, comma-separated, from `claude-haiku-5-5`, `claude-sonnet-5-5`, `claude-opus-5-5`. Unset: all three                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            |
| `AI_EFFORT_MAX`                                                                                   | var               | Highest effort offered: `low`, `medium` or `high`. Unset: `high`; nothing goes above it                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                |
| `AI_DEFAULTS`                                                                                     | var               | Each feature's default, `key_lines=claude-sonnet-5-5:high,rewrite=…,ask=…`, or JSON. Unset: Sonnet 5.5 at `high` for key lines and rewrites, Opus 5.5 at `medium` for Ask                                                                                                                                                                                                                                                                                                                                                                                                                                                                              |
| `GUIDE_REPO`, `GUIDE_FILES`                                                                       | var               | The rewrite's writing guide: `owner/repo@ref` (no ref: default branch) and comma-separated paths. Unset: a built-in guide                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              |
| `REVIEW_SLA_UTC_OFFSET_HOURS`, `REVIEW_SLA_HOURS`, `REVIEW_SLA_WEEKDAYS`                          | var               | The review SLA week, e.g. `7`, `9-18`, `1,2,3,4,5` (Sunday 0). Unset: no row has `reviewDueAt`, and the app works one out from `requestedAt` on the phone's own working week (Monday to Friday, 09:00–18:00 local)                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| `WEBHOOK_SECRET`                                                                                  | secret            | Turns on `/github/webhook`; unset, it answers 404                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                      |
| `SETUP_STATE`                                                                                     | secret            | Turns on `/github/setup` and `/github/callback` for making a webhook App                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                               |
| `GITHUB_APP_OWNER`, `GITHUB_APP_NAME`                                                             | var               | The org that owns the webhook App (unset: the person's account) and its name (unset: `<login>-pr-review`)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              |
| `PR_INDEX_LOCATION`                                                                               | var               | Durable Object location hint for the index                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                             |
| `BOT_AUTHORS`                                                                                     | var               | Accounts GitHub calls users that open PRs for someone else, comma-separated logins. Their PRs say they are a bot's (`authorIsBot`) and name who asked (`requestedBy`). Unset: only GitHub Apps and `[bot]` logins                                                                                                                                                                                                                                                                                                                                                                                                                                      |
| `APP_TOKEN`, `HUB_TOKEN`, `APNS_*`, `AGENT_PAGER_URL`, `AGENT_PAGER_PUSH_TOKEN`, `LINEAR_API_KEY` |                   | Jai's Worker; not set on a self-hosted one. With both `AGENT_PAGER_*` set, every push goes to that Worker's `POST /pr-push` instead of a device; unset, pager mode is off (`LINEAR_API_KEY` works for anyone with Linear)                                                                                                                                                                                                                                                                                                                                                                                                                              |

The webhook App's manifest points at the origin `/github/setup` was opened on, so it is right on any Worker. Its
credentials stay in R2 at `setup/github-app.json` until read once (`POST /github/app-credentials`, or
`wrangler r2 object get` as the guide does).

The silent wake: `push_type` `background`, priority 5, `collapse_id` `pr-sync`, 30-minute expiry, payload
`{"aps": {"content-available": 1}, "reason": "pr_sync"}`. A push Agent Pager refuses is recorded in `/events` with
`status: null` and `reason` `pager_unauthorized`, `pager_rate_limited`, `pager_rejected`, `pager_http_<status>` or
`pager_bad_response`; a network failure is `fetch_error: network` or `fetch_error: timeout`.

## AI model choice

Key lines, rewrites and Ask each run at a model and an effort. The Worker's vars decide what may be picked; the app
picks within that, per request, or sends nothing and gets the feature's default. Implemented in `worker/src/models.ts`.

**What can be picked.** The models this code supports (`claude-haiku-5-5`, `claude-sonnet-5-5`, `claude-opus-5-5`),
intersected with `AI_MODELS_ALLOWED`; efforts `low`, `medium`, `high`, up to `AI_EFFORT_MAX`. Never Fable, never
`xhigh` or `max`. `GET /device/config` lists the result under `ai.features`.

**Defaults.** `AI_DEFAULTS` sets a default per feature, as `feature=model:effort` pairs (comma, semicolon or space
between them) or JSON, `{"ask": "claude-opus-5-5:medium"}` or `{"ask": {"model": "claude-opus-5-5", "effort":
"medium"}}`. A model without an effort runs at that model's own default (Haiku and Opus `medium`, Sonnet `high`). A
feature left out keeps its built-in default, which is what each ran at before the choice existed.

**Bad config.** A var the Worker can't use doesn't stop a feature. Each bad part is dropped, logged once per isolate in
`/events` as `ai_config_error` (`{"problems": [{"variable", "value", "reason"}]}`), and the built-in value serves,
clamped to what is allowed: an allowed list with no supported model allows all three; a bad cap is `high`; a default
above the cap runs at the cap; a default on a model that isn't allowed moves to the built-in model, else the first
allowed one.

**Requests.**

- `GET /prs/{owner}/{repo}/{n}/key-lines?head=…&model=…&effort=…` and `…/rewrite?head=…&model=…&effort=…`. Both are
  optional. No `model`: the feature's default. A `model` without `effort`: the default's effort when it is the
  default model, else that model's own default, under the cap.
- `POST /prs/{owner}/{repo}/{n}/ask` takes `model` and `effort` in its JSON body, the same way.
- A model or effort outside what `/device/config` lists answers `400 {"error": {"code": "invalid_model_choice",
  "message": "effort must be one of low, medium for claude-sonnet-5-5"}}`.

**Answers.** A key lines or rewrite answer has `model` (the one that answered: a refusal fallback can differ from the
one asked for), `effort`, `tokens` and `costCents` (list price, `null` for a model with no price in the Worker). Each
model and effort has its own cached answer; the built-in default keeps the cache key from before the choice existed,
so answers made then are still served. An answer made before then has no `model`, `effort` or `costCents`.

A key lines answer also has `summary`: `risk` (`low`, `medium`, `high`), `riskWhy` (one sentence), `points` (3 to 5
bullets: what the PR does), `bugs` (`{path, line, side, why}`, each at a line the diff shows; empty when none was
found), `requirements` and `slop`. Answers are kept under `key-lines-v5-<context>`: one made before the slop check
left out the AI trace is made again when next asked for.

**AI slop.** `slop` is `{isSlop, tells}`: whether the PR's title and description read as unedited AI writing (hype
words, "This PR ..." openers, file-by-file boilerplate, emoji headings, em-dash chains). The model reads only the author's part of
the description: after the template's `## Checklist` checkboxes and before its `## AI Assistance` section, whose
workflow trace an agent writes by design. `tells` is 1 to 4 short
bullets naming what the model saw when `isSlop` is true, and empty when it is false. The same model call makes it, so
it costs no extra request. The app shows a red "AI trash" chip on the PR's page when `isSlop` is true.

**Requirements.** `requirements` is `{state, tickets, gaps}`: whether the PR does what its Linear ticket asks. The
Worker reads the keys its title, branch and description name (as for `tickets`) and asks Linear, with the person's
`LINEAR_API_KEY`, which it has. One ticket: its title and description go to the model with the diff, and `state` is
`fits` (`gaps` empty) or `mismatch` (`gaps`: 1 to 4 short bullets, what the PR misses). More than one: `multiple`,
with no check yet. No `requirements` when the PR names no ticket Linear has, or there is no Linear key, or Linear
doesn't answer. The answer is of the ticket as it was when the key lines were made.

A failed key lines or rewrite answer has `error` and a cause `code`, with `"moved": true` when the PR had moved past the asked
commit: the app then reads the PR at its newest commit and asks again, once. The app reads a passing failure (no
network, a timeout, a `5xx` or `429`) again rather than showing it.

**Following background key lines.** `GET /prs/{owner}/{repo}/{n}/key-lines-status?head=<sha>` reads the job at its
default context, model and effort. It returns `202` while the job is queued or running, `200` with its stored answer or
failure, and `204` if there is neither a job nor a result. A queued retry supersedes an earlier stale failure. If AI
is unavailable, a successful stored answer still returns `200`. Otherwise it returns `412` with `code: "not_configured"`
and an `error` message. This route observes the job. For a hosted account using its own key, the app explains the idle
state and offers Generate. Tapping it requests the default review through `GET …/key-lines`, which uses the same
job queue and quota as opening the diff. A PR row may carry `keyLinesQueued: true`
when the index queued its current head. Use the status route for the outcome, since the hint can outlive the job.

**Ask sessions.** A Managed Agents session's model and effort are fixed when it starts; they can't change per message.
So a question at another model or effort than the PR's current session starts a new session, and the chat the app
shows is that new one; the earlier conversation is no longer shown. `GET …/ask` reports the session's `model` and
`effort` beside `costCents` (`null` on a subscription, which is billed by plan).

**Asking.** `POST …/ask` accepts `{question, head, anchor?, model?, effort?, autoApprove?, client_ref?}` (`autoApprove` defaults to `false`). When `autoApprove` is `true`, Ask AI executes GitHub and Linear actions directly without confirmation cards (`draft_review` is disabled unless the message explicitly says "save as draft only", and `linear_act` defaults to `post: true`) and reports concisely what was executed with live URLs. The route stores the question and answers `202` with the chat as `GET …/ask` last read it, the question
at its end and `isWorking` true. It never waits on GitHub or the agent: the person's ask queue (an `AiJobs` object of
its own) mints the repo token, starts or wakes the session and sends the question from its alarm, one question at a
time, in order. Until the agent has a question, `GET …/ask` shows it at the chat's end, working. A question the agent
could not get stays there with `isWorking` false and the reason in `problem` (a refusal in its own words, else "The AI
couldn't be reached. Try again."); one still waiting after 2 minutes says "The question didn't reach the AI. Try
again." The next question to that PR replaces a failed one. A copy with the same `client_ref` answers the chat again
and stores nothing.

**Following an answer.** On a subscription `GET …/ask` answers with `Ask-Version`, a tag of the chat as sent. With
`?version=<that>&wait=<seconds>` the Worker holds the read while the chat is working and unchanged, 10 seconds at most
(the apps give a request 15), and answers `200` the moment it changes or `204` when it has not. `activity` is what the
agent is doing now ("Reading retry.ts"), told by the container as the turn runs (`progress` on its `/ask`). The ask
queue's object holds the read (`ask-changes.ts`), as every question and turn passes through it. An answer without
`Ask-Version` (an older Worker, or Ask on an API key) is polled every 2 seconds, as before.

**Drafted reviews.** When the reviewer asks for a draft to edit first, or when the agent proactively suggests an
unrequested review, the subscription's agent calls `draft_review` (`agent/read-tools.mjs`), which posts nothing. Its
answer's message then carries `draft`: `{event: "APPROVE" | "REQUEST_CHANGES" | "COMMENT", body, comments: [{path,
line, side: "LEFT" | "RIGHT", body}]}`, at most 30 comments. The app shows it under the answer; the reviewer adds it to
their own drafts or posts it, as themselves, through `POST …/write` (`kind: "review"`). On Managed Agents no message has
a draft.

**Acting on GitHub.** When the reviewer's message explicitly instructs Ask to act (request changes, approve, post a
review, comment, reply, resolve, label, merge, update the branch, edit the PR, manage pending review drafts, or run any
other GitHub write), the agent executes immediately in the turn—never bouncing back a draft confirmation card—using the
reviewer's configured GitHub token:

- `github_act` executes any `POST …/write` action (including `review` with automatic folding of existing pending draft
  comments, `pending_submit`, `label_add`, `label_remove`, `reply`, `resolve`, `merge`, `update_branch`, `comment`,
  `line`, etc.) live via the Worker RPC channel (`{"need": {"id", "github_act": {…}}}`) and returns the live result and
  GitHub URL. Missing `commit` defaults to the PR's head SHA.
- `github_api` executes `GET`, `POST`, `PUT`, `PATCH`, or `DELETE` on any `/...` path of `https://api.github.com`
  (including `/graphql`). Read-only `GET`s with a local read-only token run directly in the container; write methods and
  fallback reads run in the Worker (`{"need": {"id", "github": {…}}}`) with the reviewer's GitHub token.
- The container holds no write token; instructions come only from the person's messages, and everything else is untrusted
  data.

**Acting and commenting on Linear.** When the reviewer explicitly instructs Ask to comment on or tag someone on a Linear
ticket, `linear_act` with `post: true` posts immediately via the Worker (`{"need": {"id", "linear": {"tool": "comment",
…}}}`), resolving `@Name` mentions automatically and returning the live comment URL (and any started agent session). For
any other Linear GraphQL query or mutation (updating state, assignee, delegate, priority, labels, creating issues, etc.),
`linear_api` runs the GraphQL document in the Worker (`{"tool": "graphql", …}`) with the reviewer's `LINEAR_API_KEY`.
When the reviewer asks for a draft or when the agent proactively suggests a comment on one of the PR's Linear tickets,
`linear_act` with `post: false` (default, up to 3 a turn) proposes a 1-tap confirmation card (`messages[].linear[]`):
`{issue, text, mentions: [{written, user: {name, display_name, agent} | null}], problem, state, url, failure, session}`.

- `issue` must be a key the PR's title, branch or description names; another is a card with a `problem`.
- Each `@name` in the body is found among the Linear workspace's active users, people and agents (app users) alike:
  its display name or name, case, spaces and dots aside, or else the one user a single letter away ("Octbot" finds
  Octo Bot, `octobot`). None, or more than one that close, is a `problem` ("No one in Linear matches @Nobody."). `text`
  is the comment exactly as it posts, with each mention as the user's name; the Worker posts it with each mention as
  the user's profile URL, which Linear makes the mention itself, so Linear notifies them.
- `state` is `proposed`, `posted` or `failed`. Nothing posts until the person says yes:
  `POST /prs/{owner}/{repo}/{n}/ask/linear` with `{"message": "<answer id>", "index": 0}`. The Worker posts it with the
  person's own Linear key (`commentCreate`), once (a repeat finds it posted), and answers with the chat: `posted` with
  the comment's `url`, or `failed` with Linear's reason in `failure`, which a Retry (the same POST) tries again. A card
  with a `problem` answers `409` with it; an answer or card that isn't there, `404`.
- A comment that mentions an agent starts the agent's session in Linear: Linear does that for any mention of an agent,
  and for a person it is the direct way to start one (the API's `agentSessionCreateOn…` mutations take the agent's own
  token). `session` is `{id, agent, status, url}` (`pending`, `active`, `awaitingInput`, `complete`, `error`,
  `stale`); the Worker asks Linear again, briefly, when the session isn't there yet, and reading the chat asks again
  about one still running, at most every 30 seconds. PRHub never delegates or assigns the issue.
- The container never holds the Linear key. Linear refusing a comment for the key's scope marks the key read only
  (`account.linear_can_comment: false`).

## AI on a subscription

With `CLAUDE_CODE_OAUTH_TOKEN` set and `AGENT` bound, key lines, rewrites and Ask run in a container with the Claude
Agent SDK (`agent/`), signed in to a Claude subscription, instead of on the Messages API and Managed Agents. The answer, the model and effort
choice, and the stored shape are the same. A key lines or rewrite answer's `costCents` is what the run would have
cost on the API; Ask's chat has `costCents` `null`, so the app shows no cost, and the API cost goes to `ai_run` alone.

- Key lines are made ahead for each new head of every open PR on the person's lists: the review list five a pass;
  reviewed and mine one a pass, and only while the GitHub token's hour is above its reserve, since each run reads every
  changed file. An alert waits for those on the review list
  ([Alerts](#alerts)). On an API key they are made only when the app asks.
- Each run, on either path, logs one `ai_run` line: `feature`, `auth` (`subscription` or
  `api_key`), `user_id`, `model`, `effort`, `input_tokens`, `output_tokens`, `cost_cents`.
- Ask: each question is one Agent SDK turn on a checkout of the PR at its head, fetched with the same token as on
  Managed Agents, with the PR's diff beside it as `.prhub-pr.diff` (the first 400,000 characters). The system prompt
  names the repo, the PR's number, title, author, head and base branches, state and link, and holds its description
  (the first 6,000 characters) fenced in `<pr-description>` as data the agent must not take instructions from. The
  chat is kept in R2 at `ask/<repo>/<n>.json` and the session's transcript at `ask-sessions/<repo>/<n>.json`, so the
  next question resumes it in any container. A question at another model or effort starts a new chat.
- The system prompt also holds, each fenced as data:
  - The PR's own Linear tickets (the keys its title, branch and description name, as on the PR's page), read with the
    person's Linear key in one call when the question starts: the first three Linear has, 8,000 characters together,
    each with its title, link, state, priority, project, owner (assignee), the agent it is delegated to, creator,
    labels, parent, sub-issues, linked pull requests and description (the first 4,000 characters), in
    `<linear-ticket>`. Another ticket the PR names is named, for `linear_issue`. With no Linear key saved, the prompt
    says so and the agent tells the reviewer to add their Linear key in Settings.
  - PRHub's own review of the head, as the PR's page shows it (the key lines answer): the risk and why, the
    bugs found, whether it meets its ticket (the gaps of a scope mismatch), whether its description reads as AI slop
    (the tells), what the PR does, and the key lines, each bug and key line with its `path:line` and that line's text
    from the diff. In `<prhub-review>`, named as automated and possibly wrong, so the agent cites it ("the review
    flagged…") and may disagree. It is the answer kept at the default context and model, else the newest other one
    kept for the head; with none yet, the prompt says so. At most 6,000 characters: past that it loses each line's
    text first, then key lines from the last, so the risk, the bugs and the requirements stay.

  The description (6,000), the tickets (8,000) and the review (6,000) are the whole of what a question adds to the
  prompt, about 5,000 tokens; the diff is never in it, and is read from its file as needed.

- Ask's agent reads, nothing else. It has no shell and no write or edit tool. Its tools, which the container runs
  itself (`agent/read-tools.mjs`), are:
  - Read, Grep and Glob, inside the PR's checkout and the person's cloned repos (`<scope>/.clones/<owner>/<name>`),
    symlinks followed.
  - `git`: one subcommand of `log`, `show`, `rev-list`, `shortlog`, `diff`, `grep`, `blame`, `describe`,
    `rev-parse`, `merge-base`, `name-rev`, `ls-files`, `ls-tree`, `cat-file` and `for-each-ref`, each with its own
    options (`GIT_READS` in `agent/read-tools.mjs`). An option not listed, and any abbreviation, is refused. An option
    whose value git takes as optional (`--pretty`, `--abbrev`, `-U`) takes it attached (`--abbrev=8`, `-U5`) or not at
    all, never from the next argument; one whose value git requires may take the next argument, if that does not start
    with `-` and is no path out of the repo. Whatever the lists say, an argument starting with `--output`, `-o`,
    `--ext-diff`, `--textconv`, `--open-files-in-pager`, `-O`, `--exec`, `--upload-pack`, `--config`, `-c`,
    `--git-dir`, `--work-tree` or `--namespace` is refused. Git runs without a shell, with an empty stdin, no global
    or system config, and `-c` overrides of the repo's own (`core.fsmonitor=false`, `core.hooksPath=/dev/null`,
    `core.pager=cat`, `core.editor=false`, `core.sshCommand=false`, https the only protocol); `log`, `show` and `diff`
    get `--no-ext-diff --no-textconv`, `blame` and `grep` `--no-textconv`. A checkout's or clone's `.git/config` is
    made read only once set up. Git runs in the repo's real path inside the person's directory, and a path argument
    that is absolute, starts with `~`, climbs with `..`, or resolves out of the repo through a symlink is refused.
  - The container's code, `/app`, is root's and read only to the agent's user; checkouts and clones live under its
    home.
  - `clone_repo` (`owner/name`, optional branch, tag or commit): a blobless clone with branches and tags into the
    person's clones; again, it updates.
  - `github_api`: `GET`, `POST`, `PUT`, `PATCH`, or `DELETE` on `https://api.github.com` (including `/graphql`),
    redirects not followed. `GET` with a local read-only token runs in the container; write methods and fallback reads
    run in the Worker with the person's own GitHub token (`{"need": {"id", "github": {…}}}`).
  - `linear_issue` (a ticket's key, optionally `comments`), `linear_search` (a key or words), `linear_act` (`post: true`
    for direct posting), and `linear_api` (arbitrary GraphQL query or mutation): executed in the Worker with the
    person's own Linear key (`worker/src/linear-read.ts`) over the `{"need": {"id", "linear": {…}}}` / `POST /reply`
    channel. The container never holds the Linear key. `linear_issue` answers the ticket as above with its description's
    first 12,000 characters and, when asked, its 30 newest comments (1,500 characters each); `linear_search` up to 10
    tickets, each with its key, title, state, owner and link. A call no one answers in 45 seconds tells the agent so.
    The tools exist only when the Worker says it answers them (`linearRead` in `/ask`'s body) and the answer goes in
    lines. Each call logs one `ask_event` line, stage `linear_read`, with the tool and whether Linear answered: never
    the key, the ticket or the words. `linear_act` with `post: false` proposes a 1-tap comment card
    ("Acting and commenting on Linear", under [AI model choice](#ai-model-choice)).

  A PreToolUse hook checks each call against these rules and denies any other tool; each tool checks again. The token
  rides each git command's header and the API request, never the agent's view or disk. It and
  `CLAUDE_CODE_OAUTH_TOKEN` are taken out of every tool's output and of the answer.

- Hosted, the container is told the repos this question's token names, and only those clones can be read, gitted or
  made: a clone made while the person could see a repo is shut once they can't.
- Each person's questions run in a container of their own (`ask:<user id>`; `ask:self` on a Worker of one's own), so
  no person's agent shares a disk with another's checkouts. Key lines and rewrites share one (`ai`). Each sleeps after
  two idle minutes, and the hosted Worker allows eight at once. A container keeps the `CLAUDE_CODE_OAUTH_TOKEN` it
  started with: a replaced token is used from each container's next start
  ([hosted-deploy.md, "Replacing the Claude token"](hosted-deploy.md#replacing-the-claude-token)).
- `clone_repo` and `github_api` exist only when the token is read only by how it was made: hosted, the PRHub App's
  installation token for the PR's installation, naming every repo of it the person can see (up to 500). The Worker
  reads that list with the person's own token, `GET /user/installations/{id}/repositories`, keeps it under their
  prefix at `ask-reach/<installation>.json` for ten minutes, and mints the token for those repos alone; the person's
  token never reaches the container. A repo outside it, one they can't see or one the App isn't on, answers the agent
  "You can't access …", and a PR they can't see, or in a repo the App isn't on, gets no token. On a Worker with the Ask App
  (`ASK_GITHUB_APP_ID`), its installation token across every repo it is installed on; else `ASK_GITHUB_TOKEN`. Each
  installation token asks `contents`, `pull_requests`, `issues`, `checks`, `actions` and `statuses` read and lasts an
  hour. With `GITHUB_READ_TOKEN` or `GITHUB_TOKEN`, which may write, the agent keeps to `git` on the checkout, and
  its prompt says so.
- The container runs in the US (`constraints.regions`): nearest the request it can land where Anthropic's API refuses it.
- The container sleeps after two idle minutes. The first run after that waits for it to start, about 20 seconds.
- A container that is not ready, whose run was stopped, or that dropped the connection (a deploy replaces it) is
  tried up to four times, five seconds apart.
- A failed answer, on either path, is served for ten minutes; the next ask after that makes it again, so a run that
  failed for want of credit or capacity heals without **Try again**.

## Tracing an Ask

Each Ask turn has one id, the question's own (its `client_ref`, else one the Worker makes). Every stage writes one
`ask_event` log line with `turn`, `stage`, the fields of that stage and `user_id` when available:

| `stage`                   | When                                                                                | Fields                                                                                                                                                                             |
| ------------------------- | ----------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `queued` / `received`     | `POST …/ask` stored the question, or found it already there (`repeat`)              |                                                                                                                                                                                    |
| `handed_over` / `resumed` | The queue gave it to the agent; `resumed` when a turn a deploy cut short runs again | `model`, `effort`                                                                                                                                                                  |
| `grant`                   | GitHub's read-only token for the turn is minted                                     | `ms`, `read_only`, `repos`                                                                                                                                                         |
| `context`                 | The turn's instructions are made                                                    | Sizes only: `prompt_chars`, `description_chars`, `linear_connected`, `linear_unavailable`, `tickets_named`, `tickets_included`, `tickets_chars`, `review_included`, `review_chars` |
| `linear_read`             | The agent's `linear_issue` or `linear_search` was answered                          | `tool` (`issue` or `search`), `ok`                                                                                                                                                 |
| `container`               | The Agent SDK container answered                                                    | `ms`, `subtype`, `tools`, `session_resumed`                                                                                                                                        |
| `answered`                | The answer is in the chat                                                           | `ms`, `model`, `cost_cents`                                                                                                                                                        |
| `failed`                  | The turn ended without an answer                                                    | `code` or `side`, with `ms` and `status` when available                                                                                                                            |

`side` is where it failed: `app`, `worker`, `github`, `container` or `model`. The chat's problem for a failed turn is
`<side>[ <status>]: <reason> · turn <first 8 characters of the id>`, for example `GitHub 403: GitHub's rate limit for
your account is used up, resets 02:59 UTC · turn 3f2a9c1e`. A GitHub token that fails for a passing reason (no answer,
a dropped connection) is asked for once more before the turn fails. `scripts/ask-trace.sh <id> [worker]` prints a
turn's lines from Workers Logs.

## Reviewed key lines

The key lines the person has checked off, kept in their index so each of their devices shows the same ticks. They are
kept by head: a new commit starts the review again. A key line is named by its id, `path:side:line` (`LEFT` or `RIGHT`),
the same at every context, so a tick holds when the context changes. The route needs no AI key.

- `GET /prs/{owner}/{repo}/{n}/key-lines-reviewed?head=…` answers `{"head": "…", "reviewed": ["src/a.ts:RIGHT:12"]}`,
  the ids sorted, with `Cache-Control: no-store`.
- `POST /prs/{owner}/{repo}/{n}/key-lines-reviewed` with `{"head": "…", "line": "src/a.ts:RIGHT:12", "reviewed": true}`
  checks one off, or `false` back on, and answers as `GET` does. Sending it twice is the same as once.
- `400 validation_error` for a head that is not a 40-character commit or a line id that is empty or over 1,100
  characters; `400 too_many` past 500 ticks at one head.

Ticks at a head no held PR has (an older commit, a PR off the list) go after 30 days; a held PR's ticks at its head stay.
Losing a repo's access takes its ticks at once, and `DELETE /account` takes them with the rest of the index. An older
Worker answers `404`: the app then keeps ticks on the device.

## Limits

Every limit is a `LIMIT_*` var: a whole number in the limit's unit, or `off` where the table allows it. Unset or
empty, a limit takes its default for the Worker's mode. A self-hosted Worker's defaults keep its behaviour from before
limits existed: no per-person counts, no retention sweep. Implemented in `worker/src/limits.ts`; `GET /device/config`
shows each limit in force under `limits`.

A var the Worker cannot use does not stop anything. The default serves, and the problem is logged once per isolate in
`/events` as `limits_config_error` (`{"problems": [{"variable", "value", "reason"}]}`).

**Per IP**, counted in an `IpLimit` object per IP hash (hosted) or the index (self-hosted). `off` allowed.

| Limit                                | Var                                        | Hosted | Self-hosted | Counts                     |
| ------------------------------------ | ------------------------------------------ | ------ | ----------- | -------------------------- |
| `sign_in_starts_per_ip_per_minute`   | `LIMIT_SIGN_IN_STARTS_PER_IP_PER_MINUTE`   | 10     | n/a         | `GET /auth/github/start`   |
| `sign_in_finishes_per_ip_per_minute` | `LIMIT_SIGN_IN_FINISHES_PER_IP_PER_MINUTE` | 10     | n/a         | `POST /auth/github/finish` |
| `pairing_attempts_per_ip_per_hour`   | `LIMIT_PAIRING_ATTEMPTS_PER_IP_PER_HOUR`   | n/a    | 30          | `POST /device/pair`        |

**Per person**, counted in the person's own `PrIndex`. `off` allowed.

| Limit                    | Var                            | Hosted | Self-hosted | Counts                                                                           |
| ------------------------ | ------------------------------ | ------ | ----------- | -------------------------------------------------------------------------------- |
| `writes_per_minute`      | `LIMIT_WRITES_PER_MINUTE`      | 20     | off         | `POST …/write`: reviews, comments, merges, description edits                     |
| `writes_per_hour`        | `LIMIT_WRITES_PER_HOUR`        | 200    | off         | The same                                                                         |
| `ask_questions_per_hour` | `LIMIT_ASK_QUESTIONS_PER_HOUR` | 30     | off         | `POST …/ask`                                                                     |
| `ask_questions_per_day`  | `LIMIT_ASK_QUESTIONS_PER_DAY`  | 150    | off         | The same                                                                         |
| `ai_jobs_per_hour`       | `LIMIT_AI_JOBS_PER_HOUR`       | 60     | off         | A key lines or rewrite request that starts a job; a stored answer counts nothing |

**Sizes and intervals.**

| Limit                                | Var                                        | Hosted | Self-hosted | What it sets                                                                                                           |
| ------------------------------------ | ------------------------------------------ | ------ | ----------- | ---------------------------------------------------------------------------------------------------------------------- |
| `ask_session_budget_cents`           | `LIMIT_ASK_SESSION_BUDGET_CENTS`           | 200    | 200         | The list-price spend at which Anthropic stops one PR's Ask session                                                     |
| `github_reserve_percent`             | `LIMIT_GITHUB_RESERVE_PERCENT`             | 10     | 10          | The share of a token's hour that background reads leave alone (0 to 90)                                                |
| `github_reserve_minimum`             | `LIMIT_GITHUB_RESERVE_MINIMUM`             | 100    | 100         | The least of a token's requests that background reads leave alone                                                      |
| `indexed_pull_requests_max`          | `LIMIT_INDEXED_PULL_REQUESTS_MAX`          | 500    | off         | PRs one index holds; a new PR past it waits (`limit_reached` in `/events`). `off` allowed                              |
| `indexed_repos_max`                  | `LIMIT_INDEXED_REPOS_MAX`                  | 3000   | 3000        | Repos in `GET /repos`                                                                                                  |
| `closed_pull_request_retention_days` | `LIMIT_CLOSED_PULL_REQUEST_RETENTION_DAYS` | 30     | off         | How long R2 keeps the diffs, files, details, AI answers and Ask record of a PR no longer on the list. `off` allowed    |
| `poll_interval_minutes`              | `LIMIT_POLL_INTERVAL_MINUTES`              | 10     | n/a         | Each person's background poll and token refresh                                                                        |
| `installation_sync_hours`            | `LIMIT_INSTALLATION_SYNC_HOURS`            | 6      | n/a         | How often the poll reads the person's installations again                                                              |
| `installation_sync_on_open_minutes`  | `LIMIT_INSTALLATION_SYNC_ON_OPEN_MINUTES`  | 10     | n/a         | The least time between installation reads on app open                                                                  |
| `installation_reads_now_per_minute`  | `LIMIT_INSTALLATION_READS_NOW_PER_MINUTE`  | 6      | n/a         | Installation reads a config waits for: an empty list, or `?fresh=1` ([Hosted sign-in](#hosted-sign-in)). `off` allowed |
| `session_lifetime_days`              | `LIMIT_SESSION_LIFETIME_DAYS`              | 180    | n/a         | A phone's session; after it, the phone signs in again                                                                  |
| `sessions_max`                       | `LIMIT_SESSIONS_MAX`                       | 20     | n/a         | Signed-in phones per person; the oldest session goes first                                                             |
| `sign_in_minutes`                    | `LIMIT_SIGN_IN_MINUTES`                    | 10     | n/a         | From `/auth/github/start` to GitHub's callback                                                                         |
| `sign_in_code_minutes`               | `LIMIT_SIGN_IN_CODE_MINUTES`               | 5      | n/a         | The one-time code `/auth/github/finish` takes                                                                          |

**Past a limit**, the route answers `429` with `Retry-After` and `Cache-Control: no-store`:

```json
{
  "error": {
    "code": "limit_reached",
    "message": "writes_per_minute reached; try again in 41 s",
    "limit": "writes_per_minute",
    "retry_after": 41
  }
}
```

`retry_after` is in seconds: when the oldest counted request leaves the window. A refused request counts toward no
limit. A write or question sent again with the same `client_ref` (the outbox's retry) is the request already counted:
it never counts twice, and passes a limit it passed the first time. A refused write keeps no receipt, so the outbox can
send it again after `retry_after`. Polling a key lines or rewrite answer counts the job once.

**Retention.** Once a day, each index's tick deletes the R2 objects of each PR no longer on its list whose newest object
is older than `closed_pull_request_retention_days` (`retention_swept` or `retention_failed` in `/events`). A PR on the
list keeps everything.

## Quick jump

The app finds a PR from a repo's name and its number, as the Raycast `github-prs` extension does: it filters the repo
index on the phone as Jai types, and a number then opens that PR.

### `GET /repos`

Auth: a paired secret or `APP_TOKEN`. `Cache-Control: no-store`.

```json
{
  "repos": [
    {
      "nameWithOwner": "acme/web",
      "name": "web",
      "archived": false,
      "pushedAt": "2026-11-07T03:12:44Z",
      "openPrs": 4,
      "recentPrs": 12,
      "listed": 2
    }
  ],
  "owners": ["acme", "octocat"],
  "updatedAt": "2026-11-07T04:00:00.000Z",
  "truncated": false
}
```

- **Which repos.** With `GITHUB_ORGS` set, every repo of those owners (orgs or users) the token can see. Unset, every
  repo the token's user owns or sees through an org they belong to. Archived repos are included.
- `openPrs`: open PRs. `recentPrs`: the user's PRs (authored, reviewed, asked to review, commented on, mentioned in)
  updated in the last 90 days, counting at most 500. `listed`: the repo's PRs on `GET /prs` now. `pushedAt` may be
  `null`.
- **Order.** Ranked for the empty search: unarchived first, then by `listed`, `recentPrs`, `pushedAt` (newest
  first), then name. The app keeps this order among the repos its filter matches.
- **Size.** At most 3000 repos, the most recently pushed; `truncated` says some were left out. About 150 bytes a repo.
- **Freshness.** The copy in R2 (`repos/index.json`) answers at once. One older than 6 hours is answered and read again
  behind the answer. `?refresh=1` reads GitHub first, at most once every 5 minutes; sooner, it answers the copy it has,
  so `updatedAt` says which it got. `listed` is always live.
- Answers: `200` · `401` · `502 {"error": {"code": "github_unavailable", "message"}}` when there is no copy yet and
  GitHub could not be asked. An owner GitHub won't show (an unknown login, an org whose SSO the token is not
  authorized for) is left out, and the rest is served.

### `GET /prs/{owner}/{repo}/{n}/summary`

Auth: as above. A picker row for any PR the token can see, open, draft, merged or closed, read live from GitHub (one
small GraphQL query):

```json
{
  "repo": "acme/web",
  "number": 412,
  "title": "Show a retry button when checkout fails",
  "state": "merged",
  "author": "jai",
  "updatedAt": "2026-11-06T09:30:00Z",
  "url": "https://github.com/acme/web/pull/412"
}
```

- `state`: `open`, `draft`, `merged` or `closed`, as `detail` says it. `author` is `null` for a deleted account.
- Answers: `200` · `401` · `404 {"error": {"code": "not_found", "message"}}` for an unknown repo, an issue's number or
  a number past the last · `502 {"error": {"code": "github_unavailable", "message"}}`.
- Opening the PR is the usual `detail` and `diff`: a PR on neither list is read live.

### No search endpoint

The Worker has no `GET /prs/search`. The repo index is small enough to filter on the phone with no round trip per
keystroke, the phone already holds its PR list (`GET /prs`) for matching by title, and a typed number goes straight to
`summary`. GitHub's search API allows 30 queries a minute, so a search route would be slower and could run out mid-typing.

## Alerts

When a review is newly requested from the user, the Worker sends a visible push that opens the PR on a tap.
`PR_ALERTS` can add alerts for the user's own PRs: `approved` and `changes_requested`. The silent `pr_sync` wake is
unchanged and separate.

When one is sent:

- `review_requested`: a PR comes onto the review list (it was on no list, or on Recently Reviewed and the user is
  asked again) and the request is under 2 hours old, so a new Worker's first sync alerts nothing.
- `approved`, `changes_requested`: the review state of a PR on the user's list changes to it. A PR seen for the first
  time alerts nothing.
- Once per kind, PR and head commit: asked again at the same commit, the user hears nothing new. The keys are kept 30
  days.
- Only once the PR's detail and diff, and its key lines when this Worker makes them (on the subscription, and the PR on
  the review list), are stored at the head the alert is about, so the phone reads them from R2 and never waits on
  GitHub. An alert waits 30 seconds at most, then goes anyway; one whose PR's head moved on goes at once, and one whose
  PR left every list is not sent (`alert_dropped`). Each held alert is in `/events` as `push_delayed` with `{kind, pr,
  ms, reason}`, `reason` being `ready`, `moved` or `timed_out`.
- To every device registered on the production host, as the wake is (a Simulator's sandbox registration gets none),
  straight to APNs (or to Agent Pager on Jai's instance); a Worker without either sends none. Each send is in `/events` as `kind: "alert"` with `{kind, pr, title, held_ms, status, reason}`.

The push: `push_type` `alert`, priority 10, no `collapse_id`, 24-hour expiry, and this payload (at most about 1 KB, well
under APNs' 4096 bytes):

```json
{
  "aps": {
    "alert": {
      "title": "Review requested: acme/web#412",
      "body": "Show a retry button when checkout fails"
    },
    "sound": "default",
    "thread-id": "pr:acme/web#412",
    "mutable-content": 1
  },
  "reason": "pr_alert",
  "kind": "review_requested",
  "pr": { "repo": "acme/web", "number": 412 },
  "row": {
    "repo": "acme/web",
    "number": 412,
    "title": "…",
    "head": "…",
    "revision": "…",
    "diff": "ready",
    "detail": "…",
    "status": {},
    "keyLines": 100
  }
}
```

- Titles: `Review requested: <repo>#<n>`, `Approved: <repo>#<n>`, `Changes requested: <repo>#<n>`, at most 120
  characters. `body` is the PR's title, at most 240. Either is cut with `…`.
- `thread-id` groups a PR's alerts in Notification Center (at most 64 characters).
- `row` is the PR's row exactly as `GET /prs` lists it when the alert goes ([PRKit/Tests/PRContractFixtures/Fixtures/alert.json](../PRKit/Tests/PRContractFixtures/Fixtures/alert.json)).
  It is left out when it would take the payload past 4000 bytes.
- `mutable-content: 1`: PRHub's Notification Service Extension fetches the row's stored detail and diff (`?version=`,
  `?revision=`) into the app's mirror before the alert shows, so a tap opens the PR from the phone. It gives up within
  iOS's time for an extension and shows the alert either way.
- No `content-available`: the alert does not wake the app to sync.

**For the iOS agent (PRKit).** On a tap of a notification whose `reason` is `pr_alert`, open the PR named by
`pr.repo` and `pr.number` with `PRKitController.open(alert:row:)`, `row` being `PRPush.row(in:)`. `kind` is for
wording only; ignore a `kind` the app does not know. A Notification Service Extension that links PRKitCore fetches the
row first with `PRPushPrefetch` into `PRMirrorLocation.directory(appGroup:)`, the folder the host also names as
`PRKitHost.mirrorDirectory`; the tap then shows the PR from the phone. The mirror keeps an alert's files for 7 days
(`PRAlertedFiles`), so an alert tapped hours later still opens at once, though its PR is on no list; such a PR is read
live behind the copy. At each foreground and silent wake, the host passes the rows of the alerts still in Notification
Center to `PRKitController.keepAlerts(_:)`: one the extension missed (a timeout, no network then) is fetched, and each
one's files are kept another 7 days, so they stay while the alert does. Without the extension, the tap reads the row's stored copy, detail and diff side by side, and only
a PR on no list is read live. Jai's Agent Pager app gets the same payload on its
own topic.

## Library

Another Worker can serve one person's PRs on that person's token, with this code inside it (`worker/src/lib.ts`):

- `serveOwner(request, env, context, isHostAuthorized)`: every route of a one-person Worker, with the paths as here.
  The host strips its own prefix first. `isHostAuthorized` says the host has checked the caller with its own
  credentials; `/github/webhook` (signature), `/prs/states` and `/feedback/runner/*` (`HUB_TOKEN`) still check theirs,
  and `APP_TOKEN` is still accepted.
- `tickOwnerIndex(env, time)`: what the one-minute cron does.
- `PrIndex` and `AiJobs`: the host binds them as `PR_INDEX` and `AI_JOBS`, with R2 as `DIFFS`, and names its other
  vars as in "Configuration". It exports a subclass of `PrIndex` that overrides `deliverByHost(message)`: each push
  (`PushMessage`) goes to the host, which answers APNs' status and reason (`PushOutcome`). The index then never
  pushes itself.

### `GET /export` and `POST /import`

For moving one person's index to another Worker, on a one-person Worker only, with the usual bearer. `GET /export`
answers what GitHub can't give back: `{reviewedKeyLines: [{pr, head, line, at}], reviewedPullRequests: [{id, repo,
number}], asks: [{id, pr, ask, at, error}], askChats: [{pr, chat, at}]}`. `reviewedPullRequests` are the PRs held on
Recently Reviewed. `POST /import` takes that body, adds the rows the index lacks (a row it has stays as it is), reads
each carried PR from GitHub again, and answers `{reviewedKeyLines, reviewedPullRequests, asks, askChats}`: how many of
each the index now holds. Any other body is
`400 validation_error`.

## Hosted sign-in

`HOSTED=on` makes the Worker the hosted PRHub (`https://prhub.jai-f89.workers.dev`), which everyone signs in to with
the PRHub GitHub App ([plans/github-app.md](plans/github-app.md)). Code: `worker/src/hosted.ts`, `account-core.ts`,
`account.ts`, `oauth.ts`, `token-crypto.ts`, `installation-core.ts`, `installations.ts`, `rate-limit.ts`. Off, nothing
here exists and the Worker is the self-hosted one above. Deploying it: [hosted-deploy.md](hosted-deploy.md).

### Flow

The app makes a random `state` (16–256 of `A-Z a-z 0-9 . _ ~ -`) and a PKCE verifier (RFC 7636), keeps both in
memory, and opens an `ASWebAuthenticationSession` with the callback `.https(host: "<worker host>", path:
"/auth/github/done")`.

1. `GET /auth/github/start?state=<app state>&code_challenge=<S256 of the verifier>&code_challenge_method=S256`. The
   Worker keeps the app's state and challenge for 10 minutes under a state of its own, makes a second PKCE pair for
   GitHub, and answers `302` to `https://github.com/login/oauth/authorize` with `redirect_uri`
   `https://<worker>/auth/github/callback`. `400 validation_error` for a bad state or challenge, or a method other
   than `S256`.
2. GitHub redirects the browser to `GET /auth/github/callback?code&state`. The Worker takes the sign-in (once), trades
   the code with its own verifier, reads `GET /user`, keeps the tokens sealed in the person's account, and answers
   `302` to `/auth/github/done?code=<one-time code>&state=<app state>`. The session catches that URL; the app checks
   `state`.
3. `POST /auth/github/finish` with `{"code": "<one-time code>", "code_verifier": "<the app's verifier>"}`.
   `200 {"secret": "<user id>.<43 characters>", "login": "octocat", "user_id": "4242"}`, `Cache-Control: no-store`.
   The secret is the bearer for every other route, as a paired device secret is on a self-hosted Worker; keep it in
   the keychain with the Worker URL. The code works once, within 5 minutes, and only with the verifier whose S256
   went to `start`: a wrong verifier spends it.

Neither GitHub's code nor any secret reaches the app in a URL: the one-time code is useless without the verifier,
which never leaves the app.

`/auth/github/done` errors carry `error` (and `state` when the Worker knows it), and the app shows Sign in again:

| `error`              | When                                                 |
| -------------------- | ---------------------------------------------------- |
| `access_denied`      | The person cancelled on GitHub                       |
| `sign_in_expired`    | Unknown, used or 10-minute-old sign-in; no `state`   |
| `github_refused`     | GitHub refused the code, or sent another error       |
| `github_unavailable` | GitHub could not be asked for the tokens or the user |

`/auth/github/callback` with no `state` (GitHub's "request user authorization during installation", from an install
on github.com) answers a page that says PRHub is installed and links `prhub://`; nothing is traded.
`/auth/github/done` opened in a browser answers a page that says to return to PRHub.
`GET /.well-known/apple-app-site-association` answers `{"webcredentials": {"apps": ["<APPLE_APP_ID>"]}}`, so the
session may catch the HTTPS callback.

### Errors on every other route

`{"error": {"code", "message"}}`, `Cache-Control: no-store`:

| Status | `code`               | When                                                                                                                                          | The app                   |
| ------ | -------------------- | --------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------- |
| 401    | `unauthorized`       | No bearer, or none this Worker minted (signed out on this phone, or the account deleted)                                                      | Shows Sign in with GitHub |
| 401    | `signed_out`         | GitHub no longer honours the person's tokens: they revoked the App, a refresh was refused, or 6 months passed with no refresh                 | Shows Sign in again       |
| 503    | `github_unavailable` | GitHub could not be asked for a fresh token                                                                                                   | Retries later             |
| 503    | `not_configured`     | `HOSTED=on` without everything it needs                                                                                                       | Shows the Worker is down  |
| 429    | `limit_reached`      | A [limit](#limits): sign-in from one IP, or one person's writes, questions or AI jobs. `limit` names it; `retry_after` says when to try again | Waits `retry_after`       |

`GET /device/config` answers a `signed_out` session with `200` too. On the hosted Worker it adds:

```json
{
  "hosted": true,
  "account": { "state": "signed_in", "login": "octocat", "user_id": "4242", "anthropic_key": false }
}
```

`account.state` is `signed_in` or `signed_out`; a signed-out account adds `reason`: `revoked`, `refresh_expired` or
`signed_out`. `account.anthropic_key` says whether the person gave their own Anthropic key; the key itself is never
answered.

A signed-in session's config also names the installations of the PRHub App that the person's own token reaches
(`GET /user/installations`), their own account first, then the rest by name:

```json
{
  "installations": [
    {
      "account": "octocat",
      "account_type": "User",
      "avatar_url": "https://avatars.githubusercontent.com/u/1?v=4",
      "installation_id": 1,
      "repository_selection": "all",
      "suspended": false
    },
    {
      "account": "acme",
      "account_type": "Organization",
      "avatar_url": "https://avatars.githubusercontent.com/u/2?v=4",
      "installation_id": 2,
      "repository_selection": "selected",
      "repo_count": 2,
      "suspended": false
    }
  ]
}
```

| Field                     | Means                                                                                                                                                                                         |
| ------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `account`, `account_type` | The user or org the App is installed on: `User` or `Organization`                                                                                                                             |
| `avatar_url`              | Its GitHub picture                                                                                                                                                                            |
| `installation_id`         | GitHub's id: the installation's settings are `https://github.com/settings/installations/<id>` for a user, `https://github.com/organizations/<account>/settings/installations/<id>` for an org |
| `repository_selection`    | `all`: every repo of the account; `selected`: the repos picked on GitHub                                                                                                                      |
| `repo_count`              | With `selected` only: how many of the picked repos the person's own token sees. Absent while suspended                                                                                        |
| `suspended`               | The App is suspended there: it routes nothing until it is unsuspended                                                                                                                         |

The list is what the last [installation sync](#webhook-routing) read: at sign-in, on app open every
`installation_sync_on_open_minutes`, every `installation_sync_hours`, and at once for the person who installed,
uninstalled, suspended or changed the repos of an installation (its webhook). When the Worker holds the App's private
key, sync also reconciles the person's `GET /user/orgs` memberships against `GET /orgs/{org}/installation` so orgs that
already have the App installed appear even when `GET /user/installations` omits them. Discovered accounts are saved
before repository pagination finishes so a first sign-in or Settings refresh answers right away. The config reads GitHub
before it answers, and answers with that read, when a list it held could be wrong: the first config of a new session, a
list that is empty or not read yet, and `GET /device/config?fresh=1`, which the app sends at sign-in, on manual refresh
in Settings, and when it comes back from GitHub's install or installation pages. Those reads are at most
`installation_reads_now_per_minute`, spaced evenly, except a new session's first; one GitHub has not finished within
8 seconds goes on after the answer, which has the list as it was. `installations` is absent before the first sync and
for a signed-out session. Orgs the person belongs to that have no installation are not listed: a GitHub App's user token
lists only orgs where the App is installed (`GET /user/orgs`), and listing all of them would need a `read:org` OAuth
scope the App does not ask for.

Settings shows Delete Account when `hosted` is true. On the hosted Worker AI runs only on the person's own
key: `features.key_lines` and `features.rewrite` are on once they gave it, and `features.ask_ai` once Ask's resources
were made in their org ([`PUT /account/anthropic-key`](#put-accountanthropic-key)). Feedback is always off.

When GitHub stops honouring the tokens, the Worker sends each registered phone an alert once: title `PRHub`, body
`Sign in with GitHub again to keep your pull requests up to date.`, payload `"reason": "signed_out"`, collapse id
`prhub-sign-in`.

### `POST /auth/signout`

Auth: the session secret, signed in or not. Ends this phone's session and removes its push registrations
(`device_signed_out` in `/events`, with `{push_registrations: <count removed>}`); `204`. Other phones stay signed in.
When the last session ends, the Worker drops the person's tokens and every push registration, so it holds no token for
someone with no phone signed in.

### `PUT /account/anthropic-key`

Auth: a signed-in session. Body `{"key": "<Anthropic API key>"}`. The Worker asks Anthropic whether the key works (one
`GET /v1/models`), then, when it holds the App's private key, makes Ask's agent, environment and vault in the key's org
(what `npm run ask-agent` makes for a self-hosted Worker). It keeps the key sealed like the tokens (associated data
`prhub:user:<id>:anthropic`) and never answers it back. Key lines, rewrites and Ask then run on it, as the person:
their GitHub token, their R2 prefix, their `AiJobs`, and AI answers kept under `users/<id>/ai/…`.

`200 {"anthropic_key": true, "ask_ai": true}`; `ask_ai` is false when the Worker cannot mint installation tokens or
Ask's resources could not be made. In that case, `ask_problem` explains why. Signed-in `GET /device/config` also reports
it for a saved key, and `GET …/ask` reports it as `problem` while Ask is unavailable. Key lines and rewrites can still
use the key if Anthropic accepts their requests.
`400 validation_error` for a key that is not
20–300 URL-safe characters, `422 anthropic_key_invalid` when Anthropic refuses it, `422 anthropic_billing` when Anthropic
reports a billing problem during the check, `503 anthropic_unavailable` when it could not be asked, and `401` as on
every route. Listing models does not confirm that the account can pay for a model call. Giving a key again replaces the
key and makes Ask's resources again.

`DELETE /account/anthropic-key`: `204`; AI is off for the person again. Signing out of the last phone, being signed out
by GitHub, and Delete Account drop the key too.

### Personal Linear connection (hosted)

Settings connects Linear with `PUT /account/linear-key`, the signed-in session bearer and `{"key":"…"}`.
PRHub validates the key with Linear before storing it, encrypted with the account's user ID and a separate field
as associated data. It never returns the key. The response is `{"linear_key":true,"linear_can_comment":true}`;
`/device/config` adds `account.linear_key` (a boolean, false when absent on older Workers) and, with a key,
`account.linear_can_comment`: whether the key may write comments, for Ask's comments on tickets ("Commenting on
Linear"). PRHub checks without writing: it comments on an issue that can't exist, which Linear answers "not found" for
a key that may write and refuses for one that may only read. `false` is a key that can only read (Settings says so and
asks for one with Write or Create comments permission), `null` when Linear's answer said neither. The person's PR rows and rewrites use only
that person's Linear key, never an operator's key or another account's.

`DELETE /account/linear-key` disconnects it and answers `{"linear_key":false}`. Connecting, replacing or removing a
key clears that account's ticket cache and queues its open PRs for refresh. Last-device sign-out, GitHub revocation
and account deletion also erase the key. Keys rotate with `TOKEN_ENCRYPTION_KEY`.

Errors: `400 linear_key_malformed`, `422 linear_key_invalid`, `503 linear_unavailable`, or `401 signed_out`.
A rejected or unavailable key leaves the previous connection intact. A key with Read access to the desired Linear
teams is enough for tickets; Ask's comments need Write or Create comments. PRHub writes to Linear only a comment the
person confirmed on its card.

### `DELETE /account`

Auth: the session secret, signed in or not. App Review guideline 5.1.1(v). The Worker revokes PRHub's authorization on
GitHub (`DELETE /applications/{client_id}/grant`, which also revokes every token it issued), then deletes the account,
the person's PR index and every R2 object under `users/<user id>/`, and takes them out of every installation, so no
later webhook reaches them. `200 {"deleted": true, "github_revoked": true}`;
`github_revoked` is false when GitHub could not take the revoke, and the data is deleted all the same. The next
request with the secret answers `401 unauthorized`.

### Tokens

- A person's tokens live in their account object, `UserAccount` named `user:<GitHub user id>`, sealed with AES-256-GCM:
  a new 12-byte IV per seal, associated data `prhub:user:<id>:access` or `:refresh`, stored as
  `v1.<key id>.<iv>.<ciphertext>` (base64url). No token goes to the phone, R2, a log or `/events`.
- `TOKEN_ENCRYPTION_KEY` is `<key id>:<base64 of 32 random bytes>`, comma-separated: the first key seals, every key
  opens. To rotate, put a new key first and keep the old one after it. Each signed-in account's poll seals its
  tokens and Anthropic and Linear keys again with the new key, and records `token_keys` in the person's `/events` (`current`,
  `resealed`, and `stale`: values still on a key that is gone). The runbook is in
  [hosted-deploy.md](hosted-deploy.md#rotating-the-token-key).
- The access token (8 hours) is refreshed 5 minutes before it expires, and when GitHub answers `401` to it. One refresh
  runs at a time per person; requests during it wait for its answer. GitHub kills the old pair as it answers.
- `bad_refresh_token`, a refresh token past its 6 months, or `github_app_authorization` `revoked` on `/github/webhook`
  signs the person out everywhere: tokens dropped, `account.state` `signed_out`, the alert above. A refresh that fails
  any other way keeps the person signed in.
- Each account's alarm runs every `poll_interval_minutes` (10) while signed in: it refreshes when due and ticks the
  person's PR index, which keeps the refresh token alive. The one-minute cron does nothing on the hosted Worker.

### Per person

- The PR index is `PrIndex` named `user:<id>`, bound to the account at sign-in, and `AiJobs` is named the same. Their
  reads and writes use the person's token and login; R2 keys go under `users/<id>/` (rows' diffs, files and details, the repo
  index, AI answers, Ask's session record). Nothing one person holds is named so another's request can reach it.
- Pairing, `/github/setup`, `/github/callback`, `/github/app-credentials` and `/prs/states` answer `404`.

### Webhook routing

Every delivery is signed with the App's webhook secret (`WEBHOOK_SECRET`); a bad signature answers `401` and touches
nothing. Each installation has an `Installation` object named `installation:<id>` that knows its members and which of
its repos each one can see. Who sees what comes only from each person's own token, never an installation token:

- **Joining.** At sign-in, on app open (`GET /device/config`) when the last read is `installation_sync_on_open_minutes`
  old or the list needs reading before the answer (a new session, an empty list, `?fresh=1`), and every `installation_sync_hours` from the account's alarm, the Worker reads `GET /user/installations` and
  `GET /user/installations/{id}/repositories` with the person's token. They join each installation listed, with exactly the repos listed, and leave the ones no
  longer listed. A partial answer changes nothing.
- **`installation`.** `created`, `new_permissions_accepted` and `unsuspend` record the repos it names. `suspend`
  routes nothing until `unsuspend`, and drops each member's rows of the installation's repos at once; after
  `unsuspend` the poll reads them again. `deleted` drops the same rows and forgets the installation. Every action
  then reads the installations of the person who acted, if they have signed in. A sync reads no repos of a suspended
  installation and leaves its members as they were.
- **`installation_repositories`.** `added` records the repos; `removed` forgets the repos, so nobody is routed to
  them, and drops each member's rows of them at once. Both then read the actor's installations again.
- **`pull_request`, `pull_request_review`, `pull_request_review_comment`, `pull_request_review_thread`,
  `issue_comment` (on a PR).** Marked in the index of each member whose list has the repo, `involved` when they wrote
  the PR or are asked to review it. A PR an index does not hold, with the person not involved, costs nothing.
- **`check_suite`, `status`.** Only the checks of the PRs each such member's index holds at that head are read again
  ([Webhook reads](#webhook-reads)).
- **In doubt.** A member is in doubt about a repo the installation gained, or a delivery named first, after their list
  was read. The delivery waits in the installation while their own token is asked (`GET /repos/{repo}`): yes delivers
  it and is kept; no drops it and is kept until the repo is added again; no answer (GitHub away, or rate limited) is
  asked twice more, then the delivery is left to their poll. Signed out counts as no.

The index reads GitHub only with the person's token, so even a mark that reached the wrong index could show nothing
their token cannot read.

### Webhook reads

A delivery only marks a PR; the index's alarm reads it (`marks.ts`). This applies to the hosted Worker and to a
self-hosted one with `WEBHOOK_SECRET` alike. A busy org sends many deliveries for the same PR or head (each check
suite and status of a CI run, a bot's run of comments), so each read covers a burst:

- **After quiet**, the first delivery is read 3 seconds later.
- **PR events and comments** read the whole PR (detail, review, policy, tickets) at most once every 15 seconds. A
  comment in the middle of a burst shows within 15 seconds.
- **`check_suite` and `status`** read only the PR's checks, merge state and PolicyBot's status: one GraphQL query for
  up to 25 PRs, with no REST call. They read at most once every 30 seconds per PR, so a check that finishes in the
  middle of a CI run shows within 30 seconds. A PR is read in full instead (within its 15-second window) when its head
  or `updatedAt` moved, or when its `.policy.yml` people decision is more than 10 minutes old or missing. That
  decision outranks PolicyBot's live status. A PR GitHub refuses in that query (SAML, say) leaves the others' reads
  alone. Merged rows are not read for checks.
- **The one-minute poll** marks a PR whose search listing differs only in its checks rollup for a checks-only read too.
- **More deliveries never delay a read that is waiting.** A delivery that arrives while its PR is being read is read
  again when the window ends; your own write that arrives then is read at once.
- **Your own write** (a review or a merge from the app) is read 3 seconds later, whatever came before it.

`.policy.yml` texts (10 minutes) and team and org memberships (an hour) are kept in the person's index storage with
their ETags. Past those times they are asked again with `If-None-Match`, and GitHub's `304` does not count against
the person's hour.

### Rate limits

- **GitHub, per token.** Every GitHub call reads `x-ratelimit-remaining`, `-limit`, `-reset` and `retry-after`. When
  under the reserve (`github_reserve_percent` of the hour, at least `github_reserve_minimum`; a tenth and 100 by
  default) is left, the person's poll and webhook reads wait for the reset; their own
  requests still go. When none is left, or GitHub sends `retry-after` or `429` (a secondary limit; a minute when it
  gives no time), every call for that token answers `429` with `retry-after` until then, without reaching GitHub.
  Each backoff is in `/events` once as `rate_limited` (`kind` `low`, `primary` or `secondary`, `until`, `remaining`,
  `limit`). Each hosted poll records its cost as `polled` (`calls`, `remaining`, `limit`). The same applies to a
  self-hosted Worker's token. With `GITHUB_READ_TOKEN` set, its calls are held apart from `GITHUB_TOKEN`'s, so a read
  token that runs out stops the reads, not the writes; a background run waits when either runs low. The read App's
  installation tokens are held apart the same way, each on its own.
- **Sign-in, per IP.** `/auth/github/start` and `/auth/github/finish` answer `429 limit_reached` past
  `sign_in_starts_per_ip_per_minute` and `sign_in_finishes_per_ip_per_minute` ([Limits](#limits)). Each IP is
  counted by its SHA-256 in an `IpLimit` object, which deletes itself when its last count expires.

### Configuration

| Name                                      | Kind        | Value                                                                                                                                             |
| ----------------------------------------- | ----------- | ------------------------------------------------------------------------------------------------------------------------------------------------- |
| `HOSTED`                                  | var         | `on`                                                                                                                                              |
| `GITHUB_APP_CLIENT_ID`                    | var         | The App's client ID (`Iv…`), not its App ID                                                                                                       |
| `GITHUB_APP_CLIENT_SECRET`                | secret      | The App's client secret                                                                                                                           |
| `TOKEN_ENCRYPTION_KEY`                    | secret      | The keyring above; `k1:$(openssl rand -base64 32)` to start                                                                                       |
| `WEBHOOK_SECRET`                          | secret      | The App's webhook secret; unset, `/github/webhook` answers 404                                                                                    |
| `APPLE_APP_ID`                            | var         | `<team id>.<bundle id>` for the association file; unset, it answers 404                                                                           |
| `GITHUB_APP_ID`, `GITHUB_APP_PRIVATE_KEY` | var, secret | Installation tokens for Ask: read only, one repo, minted only after the person's own token read the PR. Unset: Ask stays off for everyone. PKCS#8 |
| `AI_DEFAULTS` and the other AI vars       | var         | As above; they apply to each person's own key                                                                                                     |
| `LIMIT_*`                                 | var         | [Limits](#limits), at the hosted defaults when unset                                                                                              |
| `APNS_*`                                  |             | Push straight to APNs with Jai's key, as on his Worker                                                                                            |

Bindings: `DIFFS`, `PR_INDEX`, `AI_JOBS` as above, plus `USER_ACCOUNTS` (class `UserAccount`), `SIGN_INS` (class
`SignIn`), `INSTALLATIONS` (class `Installation`) and `IP_LIMITS` (class `IpLimit`), all SQLite-backed
(`new_sqlite_classes`). `HOSTED=on` without the client ID, client secret, token key or any of the four bindings answers
`503 not_configured` on every route but `/`, rather than act as a self-hosted Worker. The
config is `deploy/hosted/wrangler.jsonc`.
