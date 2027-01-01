# Hosted PRHub privacy policy

This policy covers the hosted PRHub service: the server that you reach when you tap **Sign in with GitHub** in the
PRHub iPhone app. Jai Govindani runs it on Cloudflare. If you connect your own Worker instead, [PRIVACY.md](../../PRIVACY.md)
applies, and Jai receives none of your data.

The hosted service has no ads. It sells nothing and shares your data with nobody for
their own use. The app sends anonymous usage data to PostHog, which you can turn off in Settings: see
[Anonymous usage data](#anonymous-usage-data).

## What the service stores

When you sign in, GitHub gives the service your GitHub user ID and username. It also gives tokens that act as you
through the PRHub GitHub App. The service stores these items:

- **Your GitHub tokens.** They are encrypted with AES-256-GCM before they are stored. They never go to your phone, a
  log or another person.
- **Your sessions.** Each signed-in phone has a session secret. The service stores only its SHA-256 hash.
- **Copies of your pull requests.** The service stores the pull requests on your list: titles, descriptions, diffs,
  comments, checks and review state. It also stores a list of the repos that you can see, for quick jump. It reads
  them from GitHub with your own token, so it holds only what you can see.
- **Your installations.** The service records which PRHub App installations you belong to and which of their repos
  you can see. It uses this record to send each GitHub notification only to the people who can see that repo.
- **Your Anthropic API key, if you give one.** It is encrypted as the tokens are, and never sent back to your phone.
- **Your Linear API key and ticket details, if you connect Linear.** The key is encrypted and never returned to your phone. Ticket titles, links, statuses and assignees' names are cached for your PRs.
- **AI answers.** Key lines, rewrites and the record of your Ask conversations, when you use them.
- **Your feedback.** What you send from the Feedback tab, and the link to the issue it opened, so that you can
  follow the chat in the app.
- **Your phone's push token**, when you allow notifications. The service uses it to send pushes to your phone.
- **Energy and performance reports, only for accounts the operator lists.** For a battery study, the service may
  turn on Apple's MetricKit reports for named accounts (`METRICKIT_LOGINS`); today only the operator's own. Those
  phones send the daily report iOS makes (CPU, energy, network, launch and hang times, and crash and hang call
  stacks of PRHub itself), with the app build, iOS version and phone model. They contain no PR content and are
  deleted with the account. No other account sends them.
- **Activity records.** The last 5,000 events of your account, such as syncs, pushes and errors, so that problems
  can be found. They contain no PR content.
- **Request counts.** The service counts your requests to enforce its limits. It counts sign-in attempts by a hash of
  the IP address, never the address itself.

## Where your data goes

- **GitHub** receives your reads and your actions, such as reviews, comments and merges, sent with your own token.
- **GitHub, in public: your feedback.** Feedback that you send from the Feedback tab opens a public issue on
  github.com/jai/prhub (unless Jai has asked you to test with him, when it goes to a private coding chat), with your words, your screenshots, your GitHub username and the app's build number. Anyone can
  read it. Your replies in the app become comments on it. The screenshots are served by the service at links that
  anyone with the issue can open. Delete Account does not remove the issue or its screenshots: ask Jai to remove them.
- **Anthropic** receives PR diffs, descriptions and your questions only when you give your own Anthropic API key and
  use an AI feature. The calls run on your key and in your Anthropic organization, and Anthropic's terms cover them.
- **Apple** receives the pushes for your phone through its push service.
- **Cloudflare** hosts the service and stores the data above. Cloudflare keeps the service's logs for up to 7 days.
  Cloudflare records request methods, URLs, headers and response statuses. The service removes query strings
  from the recorded URLs, so search terms, file paths, commit IDs and sign-in codes stay out. A URL can still
  include a private repository's owner and name and PR number. Headers can include your IP address. Cloudflare
  redacts sensitive values such as authorization headers. It also records uncaught exceptions, which can include
  error messages and stack traces.
  The Worker logs operational details such as your GitHub user ID, error codes, counts and timings.
  For each write to a PR it logs the kind of write (for example a review or a comment), the response status and
  how long GitHub and the PR refresh took. That line holds no user ID, review verdict or text, but Cloudflare keeps
  it with the request's URL, which includes the repository and PR number.
  AI logs can include the feature, model, tools, token counts, estimated cost and Ask turn ID.
  Approval diagnostics require a separate choice in Settings.
- **PostHog** receives the app's anonymous usage data, below. PostHog processes it for Jai in its EU region
  (Frankfurt).

## Review diagnostics

**Share review diagnostics** is off by default. Turning it on in **Settings** applies to your signed-in GitHub
account on this device. It works independently of **Share anonymous usage**.

Even with the switch off, Cloudflare's request records include the repository and PR number in approval URLs,
and turning it on adds the approval steps and results.

With this switch on, the hosted Worker logs your GitHub user ID, repository name (including private repositories)
and PR number when you open the approval box, dismiss it without submitting, submit an approval or receive a
success or failure. It also logs the HTTP response status for each approval write. The logs contain no review
text, PR titles or bodies. Cloudflare keeps them for up to 7 days. PostHog receives none of these diagnostics.
Turning the switch off stops both kinds of approval logging for new requests from this device.
Signing out or deleting the account clears this choice on the device.

## Anonymous usage data

The app, not the hosted service, tells Jai which screens and features people use, so that he can make PRHub better.

- **What is sent.** Which screen shows, such as the PR list or Settings, and actions such as signing in, opening a PR,
  a sync, setting or removing your Anthropic key, and a change to the diff font. Opening a PR also sends how it was
  opened (an alert, the list or a link), whether the phone already had it, and how many milliseconds it took; an alert
  sends whether the phone fetched its PR before you tapped it, and how long that took. Failures send only a short error
  code, such as `github_unavailable`; a request to the service that fails sends what it was for (such as the PR list or
  Feedback) and its HTTP status, or that the phone was offline. Each event also carries the app version, the iOS version, the device model, the
  screen size, and the phone's language and time zone.
- **What is never sent to PostHog.** Your GitHub user ID, username or email, repo and organization names, PR titles, file paths,
  code, comments, your Anthropic and Linear keys, your push token, and anything that you type. The app cannot attach these: each
  event can carry only values from a fixed list.
- **It is anonymous.** The app makes a random ID on your phone. It is not linked to your GitHub account or to your
  account on the hosted service. PostHog makes no profile of you and does not find your location from your IP
  address. The app records no screen content, no taps and no session replays. It does not use the advertising
  identifier (IDFA) and does not track you across other companies' apps or websites.
- **Turn it off.** Open **Settings** and turn off **Share anonymous usage**. The app stops sending usage data and
  forgets its random ID.

Because the usage data has no link to your account, Delete Account cannot find it. It is deleted on the schedule
below.

## How long data is kept

| Data                                        | Kept until                                                                              |
| ------------------------------------------- | --------------------------------------------------------------------------------------- |
| GitHub tokens and Anthropic key             | You sign out of your last phone, revoke the PRHub App on GitHub, or delete your account |
| A session                                   | You sign out of that phone, or 180 days pass                                            |
| Copies of a pull request and its AI answers | 30 days after the pull request leaves your list, while you are signed in                |
| Activity records                            | 5,000 newer events replace them                                                         |
| Sign-in attempt counts                      | The one-minute window ends                                                              |
| Anonymous usage data, at PostHog            | One year after it is sent                                                               |

When you sign out of your last phone, the service drops your tokens, your Anthropic and Linear keys and your push tokens. It keeps
your copies of pull requests, so that they are there when you sign in again. To remove them, delete your account.

## Deleting your account

In PRHub, open **Settings** and tap **Delete Account**. The service then does these things:

1. It asks GitHub to revoke PRHub's authorization and every token GitHub issued to PRHub for you.
2. It deletes your account, your tokens, your Anthropic and Linear keys, your sessions and your push tokens.
3. It deletes your copies of pull requests, AI answers, activity records and queued AI work.
4. It removes you from every installation, so no later GitHub notification reaches you.

Deletion is immediate and cannot be undone. The Ask agent, environment and vault that PRHub made in your Anthropic
organization stay there. Delete them in the Anthropic Console.

## Contact

For questions about this policy, open an issue on [jai/prhub](https://github.com/jai/prhub/issues/new).

### Optional Linear connection

When you connect Linear in Settings, PRHub validates and stores your personal API key encrypted, separately for
your GitHub account. It uses the key to read ticket titles, links, statuses and assignees' names for your PRs and ticket text for
rewrites. PRHub writes to Linear only when you post a comment Ask AI proposed: you see the comment, and who it
mentions, on a card, and nothing posts until you tap Post to Linear (or say "go"). It posts as you, with your key, and
PRHub then reads the agent session the comment started, if it mentions an agent. To check whether the key may write,
PRHub tries a comment on an issue that doesn't exist, which posts nothing. The key never goes to the AI's container.
The key is never returned to the app. Disconnecting removes it and clears
the ticket cache; signing out of your last device, revoking GitHub access or deleting your account also removes it.
Linear's terms cover these requests.
