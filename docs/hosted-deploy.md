# Deploying the hosted PRHub Worker

The hosted Worker is the one everyone signs in to with the PRHub GitHub App ([api.md, "Hosted
sign-in"](api.md#hosted-sign-in); [plans/github-app.md](plans/github-app.md)). It is the `worker/` code with
`HOSTED=on`, deployed as `prhub` on Jai's personal Cloudflare account, at `https://prhub.jai-f89.workers.dev` until a
custom domain is chosen. Self-hosted Workers use [deploy/AGENTS.md](../deploy/AGENTS.md) instead.

## Before the first deploy

- The GitHub App exists ([plans/github-app.md, "Creating the App"](plans/github-app.md#creating-the-app)) and its
  credentials are in the password manager item `PRHub GitHub App`.
- The Cloudflare account has the Workers Paid plan (Durable Objects with SQLite) and R2.
- A Cloudflare API token for that account with Workers Scripts Edit, Workers R2 Storage Edit and Account Settings
  Read, in the environment as `CLOUDFLARE_API_TOKEN`. Never print it.

## Configuration

`deploy/hosted/wrangler.jsonc` is the config, committed. Six values stay out of this public repo and come from the
repo's Actions settings at deploy: the account (`CLOUDFLARE_ACCOUNT_ID`, which wrangler reads from the environment) and
five vars, each a `wrangler deploy --var`. Four are repo variables; `PRHUB_BOT_AUTHORS` is a repo secret, because a
variable's value is printed in the deploy log, which is public:

| Repo variable (or secret) | Worker var | Value |
|---|---|---|
| `CLOUDFLARE_ACCOUNT_ID` | (the account) | The account's ID |
| `PRHUB_GITHUB_APP_ID` | `GITHUB_APP_ID` | The App's App ID |
| `PRHUB_GITHUB_APP_CLIENT_ID` | `GITHUB_APP_CLIENT_ID` | The App's client ID (`Iv…`) |
| `PRHUB_APNS_KEY_ID` | `APNS_KEY_ID` | The ID of Jai's APNs key |
| `FEEDBACKKIT_PUBLIC_URL` | `FEEDBACKKIT_PUBLIC_URL` | FeedbackKit's public URL |
| `PRHUB_BOT_AUTHORS` (secret) | `BOT_AUTHORS` | The machine accounts that open PRs for people: GitHub logins, comma-separated. Optional |

`BOT_AUTHORS` is how the Worker knows that an account GitHub calls a user is a bot's. A PR such an account opens leads
with the person it was opened for, its Linear ticket's owner first, on its page and in the list, whether or not Linear
delegated the ticket to an agent. Not set, such a PR shows a person only when its ticket is delegated. To change it:
the repo's Settings, Secrets and variables, Actions, Secrets (`gh secret set PRHUB_BOT_AUTHORS -R jai/prhub`); it takes
effect at the next `worker-v` release.

Secrets, each with `wrangler secret put`, from the password manager:

| Secret | Value |
|---|---|
| `GITHUB_APP_CLIENT_SECRET` | The App's client secret |
| `GITHUB_APP_PRIVATE_KEY` | The App's private key as PKCS#8: `openssl pkcs8 -topk8 -nocrypt -in <key>.pem` |
| `WEBHOOK_SECRET` | The App's webhook secret |
| `TOKEN_ENCRYPTION_KEY` | `k1:` and `openssl rand -base64 32`; rotation in [api.md, "Tokens"](api.md#tokens) |
| `APNS_KEY_P8` | Jai's APNs key (`.p8`) |
| `FEEDBACKKIT_TOKEN` | The FeedbackKit Worker's `CALLER_TOKEN` ([jai/feedbackkit](https://github.com/jai/feedbackkit/blob/main/docs/worker.md)): Feedback goes there |
| `SERVICE_USER_ID` | The single numeric GitHub user ID that a hosted `SERVICE_TOKEN` caller may name. Keep the value in the hosted Worker's private configuration. |

Before deploying a Worker that uses `SERVICE_USER_ID` with an existing `SERVICE_TOKEN`, provision the private binding with the numeric ID configured on the calling service. A valid service token with a well-formed ID gets `503 not_configured` while that binding is missing or invalid, or `403 forbidden` if it names a different ID.

Each person acts with their own GitHub token. With `AI_ON_API_KEY=on`, people can add an Anthropic API key
in Settings > AI for key lines, rewrites and Ask. Ask also requires Managed Agents resources in their Anthropic
organization and a GitHub App installation covering the PR. Only the account configured by `SERVICE_USER_ID`
can use `CLAUDE_CODE_OAUTH_TOKEN` while it has no enabled API key.
The deploy builds the Agent SDK container from `agent/Dockerfile`, so it needs Docker.

Limits take their hosted defaults ([api.md, "Limits"](api.md#limits)). To change one, add its `LIMIT_*` var to the
rendered config's `vars` and deploy again. `GET /device/config` shows the limits in force, and a value the Worker
cannot use is in `/events` as `limits_config_error`.

## Deploy

CI deploys the hosted Worker: [workflow.md](workflow.md). The repo variables above and the secret
`CLOUDFLARE_API_TOKEN` are set once.

By hand, only in an emergency Jai asks for, and for the first setup. From the repo root:

```sh
(cd worker && npm ci && npm test && npm run typecheck)
npx wrangler@4 r2 bucket create prhub-hosted          # once
cd worker
CLOUDFLARE_ACCOUNT_ID=$ACCOUNT_ID npx wrangler@4 deploy --config ../deploy/hosted/wrangler.jsonc \
    --var "GITHUB_APP_ID:$APP_ID" --var "GITHUB_APP_CLIENT_ID:$CLIENT_ID" \
    --var "APNS_KEY_ID:$APNS_KEY_ID" --var "FEEDBACKKIT_PUBLIC_URL:$FEEDBACKKIT_PUBLIC_URL" \
    --var "BOT_AUTHORS:$BOT_AUTHORS"
```

Then each secret, piped so it is never printed or kept in the shell history:

```sh
<read the value from the password manager> | npx wrangler@4 secret put <NAME> --config ../deploy/hosted/wrangler.jsonc
```

Until every secret and binding is there, every route but `/` answers `503 not_configured`.

Deploy only with `wrangler deploy` and this config. An upload through the Cloudflare API (a script upload, Executor's
`cloudflare` tools, the dashboard's editor) does not send the `containers` block, so `AgentContainer` loses its
container: every Ask and key lines run on the subscription then fails with `AI container: Containers have not been
enabled for this Durable Object class`. The fix is a `wrangler deploy` as above. `GET
/accounts/<id>/workers/scripts/prhub/deployments` shows each deploy's `source`; the newest must be `wrangler`.

## Check

```sh
URL=https://prhub.jai-f89.workers.dev
curl -s $URL/                                                     # hello world
curl -s $URL/.well-known/apple-app-site-association               # {"webcredentials": …}
curl -s -o /dev/null -w '%{http_code}\n' "$URL/auth/github/start"  # 400: no state or challenge
curl -s -o /dev/null -w '%{http_code}\n' $URL/prs                  # 401: no session
```

Then sign in from the app, open the App's Advanced settings on GitHub, and check that recent deliveries answer `202`.
`GET /events` with the session shows `polled` every 10 minutes, and `rate_limited` if GitHub asked a token to wait.
Logs: `npx wrangler@4 tail prhub --config ../deploy/hosted/wrangler.jsonc --format pretty`.

`deploy/hosted/wrangler.jsonc` is gitignored; never commit it or any value above.

## Replacing the Claude token

The secret takes several accounts' tokens, separated by commas: `tokenA,tokenB,tokenC`. A run that hits one account's
limit goes again on the next (`agent_account_spent` in the Worker's log says which).

`CLAUDE_CODE_OAUTH_TOKEN` reaches a container when the container starts, and a running one keeps the token it started
with. Setting the secret restarts nothing by itself:

1. Set the secret, piped as above.
2. Each container takes the new token at its next start, after it has been idle for two minutes and gone to sleep.
   `agent_container_stopped` in the logs is that sleep.
3. Check that the next run answers: an `ai_run` line with `auth: "subscription"`, and no `agent_container_failed`. A
   failed key lines job is tried again 30 minutes after its last try, so allow that long.

A container that is never idle for two minutes keeps the old token. A deploy that changes `agent/` replaces every
container at once. Before 14 November 2026 no container slept at all, and a replaced token did nothing until a deploy.

## Rotating the token key

`TOKEN_ENCRYPTION_KEY` seals each person's GitHub tokens, Anthropic key and Linear key. Rotate it when it may have leaked, and
otherwise once a year.

1. Make a new key and store it in the password manager item `PRHub GitHub App` beside the old one. Give it the next
   id: `k2` after `k1`.

   ```sh
   echo "k2:$(openssl rand -base64 32)"
   ```

2. Put the new key first and keep the old one after it, comma-separated, and set the secret:

   ```sh
   <read "k2:…,k1:…" from the password manager> | npx wrangler@4 secret put TOKEN_ENCRYPTION_KEY --config ../deploy/hosted/wrangler.jsonc
   ```

   The new key seals from now on. Both keys open.
3. Wait for two poll intervals (`poll_interval_minutes`, 10 by default). Each signed-in account's poll seals its
   values again with the new key. A signed-out account holds no token or key.
4. Check. In your own `/events`, `token_keys` shows `"current": "k2"` and what was sealed again. Across accounts,
   `npx wrangler@4 tail prhub --config ../deploy/hosted/wrangler.jsonc --search token_keys` shows each account's report
   as its poll runs; any report with a non-empty `stale` names values still on the old key.
5. When no report has a non-empty `stale`, set the secret to the new key alone (`k2:…`), and delete the old key from
   the password manager.

If an old key leaves the keyring too soon, the values it sealed no longer open. Those accounts report them in
`stale`, and the Worker answers `503 github_unavailable` for them until the old key is back in the keyring. Each
person can also sign in again, which seals new tokens with the new key.
