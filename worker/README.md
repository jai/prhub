# PRHub Worker

The backend for [PRHub](../README.md), deployed to your own Cloudflare account. To deploy it, have your coding agent
follow [deploy/AGENTS.md](../deploy/AGENTS.md), the deployment guide.

## What it does

- Keeps a copy of your open PRs: the ones waiting on your review, your own, and the ones you reviewed.
- Checks GitHub every minute with your personal access token (PAT). An optional GitHub App sends
  webhooks, so updates arrive in seconds.
- Stores each PR's diff in R2 (Cloudflare's object storage) and serves it to the app.
- Sends your reviews, comments and merges to GitHub as you, with your PAT.
- With an Anthropic API key: picks the key lines of a diff, rewrites PR descriptions, and runs Ask AI.

## Cost

- Cloudflare: the Workers Free plan is enough for one person. The Worker uses Durable Objects with SQLite storage,
  which the free plan includes.
- R2: asks for billing details when you turn it on, even on the free plan. The diffs of one person's PRs fit in its
  free tier.
- Anthropic, if you turn on the AI features: model calls bill to your key. Ask AI stops a PR's session at $2.

## Logs

What Workers Logs keep (jai/prhub#213): request paths, headers and statuses, where a path can include a repository
and PR number, and the Worker's own events, which carry no repository names, PR numbers or free-form errors
(a6b1d9a). Approval diagnostics, logged only when a device turns them on, add the repository and PR number
(25d9e42). Both Worker configs drop query strings, so one-time sign-in and setup codes, search terms and file paths
stay out (f2b6e25).

Every write with a JSON body logs `write_result` (jai/prhub#109): the kind (`review`, `comment`, `merge`, … or
`invalid`), `answer` (`detail`, or `confirmed` when the app asked to be answered once GitHub took it), the HTTP status,
`outcome` (`answered`, or `threw` with status 500 when the write threw), `github_ms` (the GitHub call or calls,
including a pending review's several calls and its retry), `reread_ms` (everything after GitHub took the write and its
receipt was saved: the PR re-read and storing it) and `total_ms`. Its own fields hold no review verdict, account or
text, but Workers Logs keeps the line with the request's URL, which names the repository and PR. `github_ms` is null
when a limit, a busy or replayed receipt, or a body that is no write answered first. `reread_ms` is null unless GitHub
took the write and the answer waited for the re-read; a 404 with a `reread_ms` is a write GitHub took whose PR the
re-read then did not find. For a `confirmed` answer the re-read runs after the answer and logs `write_readback`: the
kind, status, outcome and `reread_ms`, with the same limits. One that throws still marks the PR for its urgent full
read; one cut off at the 30 s that waitUntil allows logs nothing, and the next webhook or poll heals the row.

## Develop

```sh
npm ci
npm test                    # All unit and integration tests
npm run test:unit           # Vitest "unit" project: plain Node, no storage, network blocked
npm run test:integration    # Vitest "integration-node" (SQLite, fixtures) and "integration-runtime" (workerd)
npm run typecheck
npm run typecheck:test      # Unit and Node integration tests; runtime tests with the workerd test types
```

`vitest.config.ts` defines the three projects; each runs its files in a random order. Tests live in `test/unit/` and
`test/integration/`, with shared builders in `test/support/`.

- `test/unit/`: plain Node. `cloudflare:*` can't load, oxlint refuses `node:fs`, `node:child_process`, `node:sqlite`
  and the integration fakes there, and `test/support/no-network.ts` fails any request a test didn't stub.
- `test/integration/node/`: SQL with a fresh in-memory SQLite database per fixture, and the shared PRKit contract
  files. The network is blocked the same way.
- `test/integration/runtime/`: Cloudflare's Vitest plugin runs the production Worker entrypoint and Durable Object
  classes in workerd, with local SQLite and R2 bindings and no Cloudflare account. Unexpected outbound requests fail
  through MSW.

Run one project with `npx vitest run --project <name>`.

After a deliberate change to what the Worker sends, `UPDATE_FIXTURES=1 npm test` rewrites `PRKit/Tests/PRContractFixtures/Fixtures/`, which
PRKit's tests decode; commit both. `deploy/setup.sh` renders `deploy/wrangler.template.jsonc` into
`deploy/wrangler.jsonc` (gitignored) and deploys it. The API is in [docs/api.md](../docs/api.md).
