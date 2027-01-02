// PRHub's Worker: the PRs its owner should look at, each one's diff, and word to the phone when they change.
// Contract: docs/api.md.
import { aboutResponse, aboutStatusResponse } from "./about.ts";
import { statesRoute } from "./pr-states";
import {
  backfillSearchIndex,
  parseSearchQueryParams,
  querySearchIndex,
  type SearchPrItem,
  searchUserKey,
  upsertSearchItems,
} from "./search-index.ts";
import { worldviewResponse } from "./worldview.ts";
import { AI_NOT_CONFIGURED, AiJobs, type AiJob } from "./ai-jobs";
import { appLatest } from "./app-latest";
import { askChat } from "./ask";
import { chatOf } from "./ask-chat";
import { anthropicRunProblem, logAiProblem } from "./ai-problem";
import { heldAsk } from "./ask-held";
import { postAskLinear } from "./ask-linear";
import { acceptAsk, askPr, withQueued } from "./ask-queue";
import { bodyOf, parseApprovalStep, parseAskInput, parseKeyLineMark, parseWrite } from "./boundary";
import {
  isChangeRequestCheckKey,
  readCachedChangeRequestCheck,
  summaryOfCheckResult,
} from "./change-request";
import { eventRoute, registerRoute, unpairRoute } from "./devices";
import { metricsRoute } from "./metrickit.ts";
import {
  aiConfigOf,
  askConfigured,
  deviceConfig,
  featureKitConfigured,
  hostedAiSetupProblem,
} from "./config";
import { makesAnswers, onSubscription } from "./agent-container";
import { askEvent } from "./ask-trace";
import { counted } from "./github-calls";
import { AgentContainer } from "./agent-container-object";
import { aiJobs, askQueue, type Env, githubLogin, isSet, prIndex, scopedKey } from "./env";
import { aiStoreKey, isStaleFailure } from "./ai-run";
import {
  detailVersionOf,
  fetchDiff,
  liveDiff,
  mergedPullRequests,
  pullRequestSummary,
  readPullRequests,
  reviewWeek,
} from "./github";
import { parseRepoFullName, parseSha, prId, type RepoFullName } from "./ids";
import { DEFAULT_CONTEXT } from "./key-lines";
import { type AiConfig, type AiFeature, resolveChoice } from "./models";
import { fileRoute } from "./pr-file.ts";
import { labelsRoute } from "./pr-labels.ts";
import { reviewersRoute } from "./pr-reviewers.ts";
import { detailKey, diffKey, PrIndex } from "./pr-index";
import {
  codeHashOf,
  deviceSecretOf,
  fingerprintOf,
  isPairedSecret,
  normalizePairingCode,
} from "./pairing";
import {
  fetchRepoIndex,
  isRepoIndex,
  rankRepos,
  type RepoIndex,
  REPOS_FORCED_GAP_MS,
  REPOS_KEY,
  REPOS_RETRY_GAP_MS,
  REPOS_STALE_MS,
} from "./repos";
import { createAppPage, finishAppCreation } from "./setup";
import { type LiveRead, putVersioned, serveVersioned } from "./versioned";
import { parseDelivery, verifySignature } from "./webhook";
import { writeToGitHub } from "./write";
import type { Write } from "./write-input";
import { carryRoute } from "./carry";
import { busyAnswer, clientRefOf } from "./write-receipts";
import { featureKitRoute } from "./feedback-proxy.ts";
import { feedbackTokenRoute } from "./feedback-token.ts";

import { Installation, IpLimit, SignIn, UserAccount } from "./account";
import { accountOf } from "./account-of.ts";
import {
  authenticate,
  authenticateService,
  configInstallations,
  hostedAccountConfig,
  hostedMode,
  publicHostedRoute,
  servicePrincipal,
  servicesOf,
  userEnv,
} from "./hosted";
import {
  approvalEventLimitAnswer,
  pairingLimitAnswer,
  personLimitAnswer,
  reportedLimitsOf,
} from "./limit-enforcement";
import { LimitName } from "./limits";

export { AgentContainer, AiJobs, Installation, IpLimit, PrIndex, SignIn, UserAccount };

const PULL_REQUEST_PATH =
  /^\/prs\/([\w.-]+)\/([\w.-]+)\/(\d+)\/(diff|file|labels|reviewers|detail|summary|write|approval-event|key-lines-reviewed|key-lines-status|key-lines|rewrite|change-request-check|ask|ask\/linear)$/;
/** GraphQL's `Int`: a bigger number is no PR, and GitHub would refuse the query for it. */
const MAX_PR_NUMBER = 2_147_483_647;
const VERSION = /^[\w.:-]{1,200}$/;
const MAX_CONTEXT = 2_000;

/** An unset token admits nobody: a self-hosted Worker has no `APP_TOKEN`, and `Bearer ` must not match it. */
function hasToken(request: Request, token: string | undefined): boolean {
  if (!isSet(token)) {
    return false;
  }
  const encoder = new TextEncoder();
  const sent = encoder.encode(request.headers.get("Authorization") ?? "");
  const expected = encoder.encode(`Bearer ${token}`);
  const subtle = crypto.subtle as SubtleCrypto & {
    timingSafeEqual(a: ArrayBufferView, b: ArrayBufferView): boolean;
  };
  return sent.byteLength === expected.byteLength && subtle.timingSafeEqual(sent, expected);
}

/** Jai's app's `APP_TOKEN`, as ever, or the device secret of an app paired with this Worker, asked of the index. */
async function isAuthorized(request: Request, env: Env): Promise<boolean> {
  return (
    hasToken(request, env.APP_TOKEN) ||
    isPairedSecret(request.headers.get("Authorization"), prIndex(env))
  );
}

function errorAnswer(status: number, code: string, message: string): Response {
  return Response.json({ error: { code, message } }, { status });
}

/** `POST /device/pair` (docs/api.md): a one-time code admits the device secret sent as the bearer. */
async function pairRoute(request: Request, env: Env): Promise<Response> {
  const secret = deviceSecretOf(request.headers.get("Authorization"));
  if (!secret) {
    return errorAnswer(401, "unauthorized", "send the app's device secret as the bearer");
  }
  const limited = await pairingLimitAnswer(request, env);
  if (limited) {
    return limited;
  }
  const body = (await request.json().catch(() => null)) as { code?: unknown } | null;
  const code = normalizePairingCode(body?.code);
  if (!code) {
    return errorAnswer(400, "validation_error", "code must be the 8-character pairing code");
  }
  const fingerprint = await fingerprintOf(secret);
  const record = await prIndex(env).pair(await codeHashOf(code), fingerprint, Date.now());
  if (!record) {
    return errorAnswer(401, "pairing_code_invalid", "unknown, used or expired pairing code");
  }
  return Response.json({ role: record.role, fingerprint, label: record.label });
}

/** Config problems already in `/events` from this isolate, by the vars that caused them. */
let reportedAiConfig: string | null = null;

/** The AI model config. Its problems go to `/events` once per isolate and per value; the parsed fallbacks serve on. */
function aiConfig(env: Env, context: ExecutionContext): AiConfig {
  const config = aiConfigOf(env);
  const key = JSON.stringify([env.AI_MODELS_ALLOWED, env.AI_EFFORT_MAX, env.AI_DEFAULTS]);
  if (config.problems.length > 0 && reportedAiConfig !== key) {
    reportedAiConfig = key;
    console.error("AI model config problems", config.problems);
    context.waitUntil(prIndex(env).record("ai_config_error", { problems: config.problems }));
  }
  return config;
}

/** The request's `model` and `effort` within what this Worker allows, or a 400 saying what is. */
function choiceOf(
  feature: AiFeature,
  requested: { model?: unknown; effort?: unknown },
  env: Env,
  context: ExecutionContext,
) {
  const result = resolveChoice(aiConfig(env, context), feature, requested);
  return result.ok
    ? result
    : { ok: false as const, answer: errorAnswer(400, "invalid_model_choice", result.error) };
}

async function configRoute(
  env: Env,
  context: ExecutionContext,
  extra: object = {},
): Promise<Response> {
  aiConfig(env, context);
  reportedLimitsOf(env, (promise) => context.waitUntil(promise));
  const [login, latest] = await Promise.all([githubLogin(env).catch(() => null), appLatest(env)]);
  return Response.json(
    { ...deviceConfig(env, login, latest), ...extra },
    { headers: { "Cache-Control": "no-store" } },
  );
}

function notConfigured(what: string): Response {
  return Response.json({ error: `${what} is not set up on this Worker.` }, { status: 404 });
}

function aiNotConfigured(feature: AiJob["kind"] | "ask", env: Env, getAsk = false): Response {
  const setup = hostedAiSetupProblem(env);
  const problem = setup ?? {
    code: "not_configured",
    error: "PR Hub hasn't configured this AI feature. Contact PR Hub support.",
  };
  logAiProblem(problem.code, feature);
  return getAsk && setup
    ? Response.json(
        { ...chatOf([], null), problem: problem.error },
        { headers: { "Cache-Control": "no-store" } },
      )
    : Response.json(problem, { status: 404 });
}

/** `GET /prs/search`: searches the user's D1 FTS5 PR index, seeding open PRs & triggering backfill once. */
async function searchRoute(
  searchParams: URLSearchParams,
  env: Env,
  context: ExecutionContext,
): Promise<Response> {
  if (!env.SEARCH_DB) {
    return notConfigured("Search");
  }
  const userId = searchUserKey(env);
  const options = parseSearchQueryParams(searchParams);
  let result = await querySearchIndex(env.SEARCH_DB, userId, options);
  if (result.backfilled_at === null) {
    if (result.indexed_count === 0) {
      const open = await prIndex(env)
        .rows()
        .catch(() => ({ prs: [], synced_at: 0 }));
      const seedItems: SearchPrItem[] = [];
      for (const row of open.prs) {
        const repo = parseRepoFullName(row.repo);
        if (!repo) {
          continue;
        }
        seedItems.push({
          repo,
          number: row.number,
          title: row.title,
          state: "open",
          author: row.status?.author ?? "unknown",
          updated_at: new Date(open.synced_at || Date.now()).toISOString(),
        });
      }
      if (seedItems.length > 0) {
        await upsertSearchItems(env.SEARCH_DB, userId, seedItems);
        result = await querySearchIndex(env.SEARCH_DB, userId, options);
      }
    }
    const skipBackfill = searchParams.get("sync") === "0";
    if (!skipBackfill) {
      context.waitUntil(
        backfillSearchIndex(env).catch(() => console.error("search backfill failed")),
      );
      result = { ...result, syncing: true };
    }
  }
  return Response.json(result, { headers: { "Cache-Control": "no-store" } });
}

/** Off without `WEBHOOK_SECRET`: the one-minute poll then does it all. */
async function receiveWebhook(request: Request, env: Env): Promise<Response> {
  if (!isSet(env.WEBHOOK_SECRET)) {
    return new Response("not found\n", { status: 404 });
  }
  const body = await request.arrayBuffer();
  if (
    !(await verifySignature(body, request.headers.get("X-Hub-Signature-256"), env.WEBHOOK_SECRET))
  ) {
    return new Response("unauthenticated\n", { status: 401 });
  }
  const text = new TextDecoder().decode(body);
  const mark = parseDelivery(request.headers.get("X-GitHub-Event"), text, await githubLogin(env));
  if (mark) {
    await prIndex(env).mark(mark.repo, mark.number, mark.involved);
    if (env.SEARCH_DB && mark.searchItem) {
      await upsertSearchItems(env.SEARCH_DB, searchUserKey(env), [mark.searchItem]).catch(() =>
        console.error("search webhook upsert failed"),
      );
    }
  }
  return new Response(null, { status: 202 });
}

/** A PR's detail now, under the version the index would keep it as (`detailVersionOf`). */
async function liveDetail(repo: RepoFullName, number: number, env: Env): Promise<LiveRead> {
  const id = prId(repo, number);
  const pr = (await readPullRequests([{ id, repo, number }], env)).get(id);
  return pr
    ? {
        response: Response.json({
          ...pr.detail,
          title: pr.title,
          revision: pr.revision,
          version: pr.version,
        }),
        version: await detailVersionOf(pr),
      }
    : { response: new Response("not found\n", { status: 404 }), version: null };
}

/** Consent is per request, including outbox retries. A stale setting for another account grants nothing. */
function approvalDiagnosticsUser(request: Request, env: Env): string | undefined {
  const userId = env.SIGNED_IN_USER_ID;
  return isSet(userId) && request.headers.get("X-PRHub-Review-Diagnostics") === userId
    ? userId
    : undefined;
}

/** The authenticated session supplies the account. The only accepted body is a single step. */
async function approvalEvent(
  repo: RepoFullName,
  number: number,
  request: Request,
  env: Env,
): Promise<Response> {
  const userId = approvalDiagnosticsUser(request, env);
  if (!isSet(userId) || request.method !== "POST" || number < 1 || number > MAX_PR_NUMBER) {
    return new Response(null, { status: 404 });
  }
  const step = parseApprovalStep((await bodyOf(request))?.value);
  if (!step) {
    return new Response(null, { status: 400 });
  }
  const limited = await approvalEventLimitAnswer(env);
  if (limited) {
    return limited;
  }
  console.info("approval_event", { user_id: userId, repo, number, step });
  return new Response(null, { status: 204 });
}

/**
 * The answer the phone asks for (docs/api.md): `confirmed` answers as soon as GitHub has taken the write, and the PR is
 * read back after the answer (jai/prhub#109). Any other value, or none, as older apps send, gets the PR's detail.
 */
export const WRITE_ANSWER_HEADER = "X-PRHub-Answer";

type WriteAnswer = "detail" | "confirmed";

function writeAnswerOf(request: Request): WriteAnswer {
  return request.headers.get(WRITE_ANSWER_HEADER) === "confirmed" ? "confirmed" : "detail";
}

/** GitHub has the write. The PR's new state follows by the phone's own read. */
function confirmedAnswer(): Response {
  return Response.json({ confirmed: true });
}

async function write(
  repo: RepoFullName,
  number: number,
  request: Request,
  env: Env,
  context: ExecutionContext,
): Promise<Response> {
  const body = await bodyOf(request);
  if (!body) {
    return Response.json({ error: "That is not something the viewer can post." }, { status: 400 });
  }
  const input = body.value;
  const userId = approvalDiagnosticsUser(request, env);
  const action = parseWrite(input);
  const started = Date.now();
  const timing: WriteTiming = {};
  const answer = writeAnswerOf(request);
  let response: Response;
  try {
    response = await applyWrite(repo, number, input, action?.kind, env, timing, answer, context);
  } catch (error) {
    console.info("write_result", writeResult(action, answer, null, timing, started, Date.now()));
    throw error;
  }
  if (
    isSet(userId) &&
    (action?.kind === "review" || action?.kind === "pending_submit") &&
    action.event === "APPROVE"
  ) {
    console.info("approval_write", { user_id: userId, repo, number, status: response.status });
  }
  console.info(
    "write_result",
    writeResult(action, answer, response.status, timing, started, Date.now()),
  );
  return response;
}

/** Filled in by `applyWrite` as it goes: absent when a limit, a busy or replayed receipt, or a throw came first. */
interface WriteTiming {
  /** The GitHub call or calls for the write, whether GitHub took it, refused it or the call threw. */
  githubMs?: number;
  /** When GitHub had taken the write and its receipt was saved: what follows is what an earlier answer would skip. */
  rereadFrom?: number;
}

/**
 * Every write's outcome, for failure counts by kind and the time the answer waits after GitHub took the write
 * (jai/prhub#109). Its fields are counts only: the kind is a fixed word, with no review verdict (that stays behind the
 * review diagnostics opt-in), account or text. Workers Logs keeps it with the request's URL, which names the repository
 * and PR. A null status is a throw, logged as 500 with `outcome: "threw"` before the error goes on.
 */
function writeResult(
  action: ReturnType<typeof parseWrite>,
  answer: WriteAnswer,
  status: number | null,
  timing: WriteTiming,
  started: number,
  finished: number,
) {
  return {
    kind: action?.kind ?? "invalid",
    answer,
    status: status ?? 500,
    outcome: status === null ? "threw" : "answered",
    github_ms: action ? (timing.githubMs ?? null) : null,
    reread_ms: timing.rereadFrom === undefined ? null : finished - timing.rereadFrom,
    total_ms: finished - started,
  };
}

async function applyWrite(
  repo: RepoFullName,
  number: number,
  input: unknown,
  /** The parsed write's kind, for the read-back's log; GitHub takes no write that fails to parse. */
  kind: Write["kind"] | undefined,
  env: Env,
  timing: WriteTiming,
  answer: WriteAnswer,
  context: ExecutionContext,
): Promise<Response> {
  const ref = clientRefOf(input);
  const receipt = ref && `write:${prId(repo, number)}:${ref}`;
  if (receipt) {
    const claim = await prIndex(env).claimWrite(receipt, Date.now());
    if (claim === "busy") {
      return busyAnswer();
    }
    if (claim === "done") {
      return answer === "confirmed"
        ? confirmedAnswer()
        : (await liveDetail(repo, number, env)).response;
    }
  }
  const limited = await personLimitAnswer(
    env,
    [LimitName.WritesPerMinute, LimitName.WritesPerHour],
    receipt,
  );
  if (limited) {
    if (receipt) {
      await prIndex(env).finishWrite(receipt, false, Date.now());
    }
    return limited;
  }
  const sentAt = Date.now();
  let failure: Response | null;
  try {
    failure = await writeToGitHub(repo, number, input, env);
  } finally {
    timing.githubMs = Date.now() - sentAt;
  }
  if (receipt) {
    await prIndex(env).finishWrite(receipt, failure === null, Date.now());
  }
  if (failure) {
    return failure;
  }
  if (answer === "confirmed") {
    context.waitUntil(readBackLater(repo, number, env, kind ?? "invalid"));
    return confirmedAnswer();
  }
  timing.rereadFrom = Date.now();
  return readBack(repo, number, env);
}

/**
 * The read-back after a confirmed answer, which nobody waits on (jai/prhub#109). `write_readback` says how it went, with
 * counts only, as `write_result`: the kind, status, outcome and `reread_ms`. A read that throws still marks the PR, so
 * its urgent full read is scheduled. All of a request's waitUntil work shares 30 s after the answer: a read cut off
 * there logs nothing and leaves the row to the next webhook or poll.
 */
async function readBackLater(
  repo: RepoFullName,
  number: number,
  env: Env,
  kind: string,
): Promise<void> {
  const from = Date.now();
  let status: number | null = null;
  try {
    status = (await readBack(repo, number, env)).status;
  } catch (error) {
    await prIndex(env).mark(repo, number, true, true);
    throw error;
  } finally {
    console.info("write_readback", {
      kind,
      status: status ?? 500,
      outcome: status === null ? "threw" : "answered",
      reread_ms: Date.now() - from,
    });
  }
}

/** After GitHub took a write: the PR read again, stored and marked, and its detail as the answer for older apps. */
async function readBack(repo: RepoFullName, number: number, env: Env): Promise<Response> {
  const id = prId(repo, number);
  const index = prIndex(env);
  const [wasAsked, viewerContext] = await Promise.all([
    index.wasAsked(id),
    index.viewerTicketContext(id),
  ]);
  const pr = (
    await readPullRequests(
      [{ id, repo, number }],
      env,
      wasAsked ? new Set([id]) : new Set(),
      undefined,
      undefined,
      {
        viewerLinearName: viewerContext.viewerLinearName,
        seededTicketKeys:
          viewerContext.seededTicketKeys.length > 0
            ? new Map([[id.toLowerCase(), viewerContext.seededTicketKeys]])
            : undefined,
      },
    )
  ).get(id);
  if (!pr) {
    await index.applyWritten(id, null);
    return new Response("not found\n", { status: 404 });
  }
  const detailVersion = await detailVersionOf(pr);
  if (pr.status) {
    await putVersioned(
      env.DIFFS,
      scopedKey(env, detailKey(pr.repo, pr.number, detailVersion)),
      detailVersion,
      JSON.stringify(pr.detail),
      "application/json",
    );
  }
  await index.applyWritten(id, {
    repo: pr.repo,
    number: pr.number,
    title: pr.title,
    head: pr.head,
    revision: pr.revision,
    updatedAt: pr.updatedAt,
    version: pr.version,
    detailVersion,
    status: pr.status,
  });
  if (pr.status) {
    await index.mark(repo, number, true, true);
  }
  return Response.json({
    ...pr.detail,
    title: pr.title,
    revision: pr.revision,
    version: pr.version,
  });
}

/** The answer if it is there, and 202 while the job runs. A model call outlasts any one request. */
async function aiAnswer(job: AiJob, isRetry: boolean, env: Env): Promise<Response> {
  const key = aiStoreKey(job, env);
  if (isRetry) {
    await env.DIFFS.delete(key);
  }
  const stored = await env.DIFFS.get(key);
  if (stored) {
    const body = await stored.text();
    if (!isStaleFailure(body, stored.uploaded, Date.now())) {
      return new Response(body, { headers: { "Content-Type": "application/json" } });
    }
    await env.DIFFS.delete(key);
  }
  const limited = await personLimitAnswer(env, [LimitName.AiJobsPerHour], key);
  if (limited) {
    logAiProblem("ai_job_limit", job.kind);
    return limited;
  }
  try {
    await aiJobs(env).enqueue(job, isSet(env.SIGNED_IN_USER_ID) ? env.SIGNED_IN_USER_ID : null);
  } catch {
    const problem = {
      code: "ai_queue_unavailable",
      error: "PR Hub couldn't start this AI job. Wait a minute and reopen the PR.",
    };
    logAiProblem(problem.code, job.kind);
    return Response.json(problem, { status: 503 });
  }
  return Response.json({ status: "working" }, { status: 202 });
}

function aiRoute(
  kind: "key_lines" | "rewrite",
  repo: RepoFullName,
  number: number,
  params: URLSearchParams,
  env: Env,
  executionContext: ExecutionContext,
): Promise<Response> {
  const head = parseSha(params.get("head"));
  const context = Number(params.get("context") ?? DEFAULT_CONTEXT);
  if (!head || !Number.isInteger(context) || context < -1 || context > MAX_CONTEXT) {
    return Promise.resolve(new Response("bad request\n", { status: 400 }));
  }
  const requested = { model: params.get("model") || null, effort: params.get("effort") || null };
  const chosen = choiceOf(kind, requested, env, executionContext);
  if (!chosen.ok) {
    return Promise.resolve(chosen.answer);
  }
  return aiAnswer(
    { kind, repo, number, head, context, choice: chosen.choice },
    params.get("retry") === "1",
    env,
  );
}

function isStoredKeyLinesAnswer(body: string): boolean {
  try {
    const answer = JSON.parse(body) as { items?: unknown; context?: unknown } | null;
    return answer?.context === DEFAULT_CONTEXT && Array.isArray(answer.items);
  } catch {
    return false;
  }
}

/** Follows the default review job without starting it. */
async function keyLinesStatus(
  repo: RepoFullName,
  number: number,
  params: URLSearchParams,
  env: Env,
): Promise<Response> {
  const head = parseSha(params.get("head"));
  if (!head) {
    return new Response("bad request\n", { status: 400 });
  }
  const job: AiJob = {
    kind: "key_lines",
    repo,
    number,
    head,
    context: DEFAULT_CONTEXT,
    choice: aiConfigOf(env).defaults.key_lines,
  };
  const headers = { "Cache-Control": "no-store" };
  const configured = makesAnswers(env);
  // Read the queue first: if the job just left it, its result is already in R2.
  const queued = configured && (await aiJobs(env).isQueued(job));
  const stored = await env.DIFFS.get(aiStoreKey(job, env));
  if (stored) {
    const body = await stored.text();
    const canServe = configured
      ? !isStaleFailure(body, stored.uploaded, Date.now())
      : isStoredKeyLinesAnswer(body);
    if (canServe) {
      return new Response(body, { headers: { ...headers, "Content-Type": "application/json" } });
    }
  }
  if (!configured) {
    const problem = hostedAiSetupProblem(env) ?? AI_NOT_CONFIGURED;
    logAiProblem(problem.code, job.kind);
    return Response.json({ ...AI_NOT_CONFIGURED, error: problem.error }, { status: 412, headers });
  }
  if (queued) {
    return Response.json({ status: "working" }, { status: 202, headers });
  }
  if (isSet(env.SIGNED_IN_USER_ID) && !onSubscription(env)) {
    console.info("key_lines_on_demand");
  }
  return new Response(null, { status: 204, headers });
}

/**
 * `GET /prs/{owner}/{repo}/{n}/change-request-check?head=<sha>&key=<checkKey>[&retry=1]`:
 * returns the cached structured verdict (`200`) or enqueues the deduplicated background check (`202`).
 */
async function changeRequestCheckRoute(
  repo: RepoFullName,
  number: number,
  params: URLSearchParams,
  env: Env,
  executionContext: ExecutionContext,
): Promise<Response> {
  const head = parseSha(params.get("head"));
  const checkKey = params.get("key");
  if (!head || !isChangeRequestCheckKey(checkKey)) {
    return new Response("bad request\n", { status: 400 });
  }
  const requested = { model: params.get("model") || null, effort: params.get("effort") || null };
  const chosen = choiceOf("key_lines", requested, env, executionContext);
  if (!chosen.ok) {
    return chosen.answer;
  }
  const job: AiJob = {
    kind: "change_request_check",
    repo,
    number,
    head,
    checkKey,
    requestedChangesAt: params.get("requestedAt") || null,
    reRequestedAt: params.get("reRequestedAt") || null,
    choice: chosen.choice,
  };
  const key = aiStoreKey(job, env);
  const isRetry = params.get("retry") === "1";
  if (isRetry) {
    await env.DIFFS.delete(key);
  }
  const stored = await env.DIFFS.get(key);
  if (stored) {
    const body = await stored.text();
    if (!isStaleFailure(body, stored.uploaded, Date.now())) {
      try {
        const result = readCachedChangeRequestCheck(body);
        try {
          await prIndex(env).changeRequestCheckFinished(
            prId(repo, number),
            checkKey,
            summaryOfCheckResult(result),
          );
        } catch {
          // The list can catch up on the next read. The detail response still has the corrected verdict.
          console.warn("Could not update the change request summary in the PR index.");
        }
        return Response.json(result);
      } catch {
        // Return the stored JSON as-is; failures carry `{ error }`.
      }
      return new Response(body, { headers: { "Content-Type": "application/json" } });
    }
    await env.DIFFS.delete(key);
  }
  const limited = await personLimitAnswer(env, [LimitName.AiJobsPerHour], key);
  if (limited) {
    return limited;
  }
  await prIndex(env).changeRequestCheckQueued(prId(repo, number), checkKey, Date.now());
  await aiJobs(env).enqueue(job, isSet(env.SIGNED_IN_USER_ID) ? env.SIGNED_IN_USER_ID : null);
  return Response.json({ status: "checking" }, { status: 202 });
}

/**
 * `GET` and `POST /prs/{owner}/{repo}/{n}/key-lines-reviewed` (docs/api.md, "Reviewed key lines"): the key lines checked
 * off at a head, kept in the index so each of the person's devices shows the same ticks.
 */
async function reviewedRoute(
  repo: RepoFullName,
  number: number,
  params: URLSearchParams,
  request: Request,
  env: Env,
): Promise<Response> {
  const pr = prId(repo, number);
  if (request.method !== "POST") {
    const head = parseSha(params.get("head"));
    return head
      ? Response.json(await prIndex(env).reviewedKeyLines(pr, head), {
          headers: { "Cache-Control": "no-store" },
        })
      : errorAnswer(400, "validation_error", "head must be the PR's head commit");
  }
  const mark = parseKeyLineMark((await bodyOf(request))?.value);
  if (!mark) {
    return errorAnswer(400, "validation_error", "send {head, line, reviewed}");
  }
  const marked = await prIndex(env).markKeyLine(
    pr,
    mark.head,
    mark.line,
    mark.reviewed,
    Date.now(),
  );
  return marked
    ? Response.json(marked)
    : errorAnswer(400, "too_many", "this PR has as many reviewed lines as it keeps");
}

/** The person's yes to a Linear comment an Ask answer proposed: it posts with their Linear key, once. */
async function askLinearRoute(
  repo: RepoFullName,
  number: number,
  request: Request,
  env: Env,
): Promise<Response> {
  const { message, index } = ((await bodyOf(request))?.value ?? {}) as {
    message?: unknown;
    index?: unknown;
  };
  if (
    typeof message !== "string" ||
    !message ||
    message.length > 100 ||
    !Number.isInteger(index) ||
    (index as number) < 0
  ) {
    return errorAnswer(400, "validation_error", "send {message, index}");
  }
  const userId =
    isSet(env.SIGNED_IN_USER_ID) && env.USER_ACCOUNTS !== undefined ? env.SIGNED_IN_USER_ID : null;
  const { status, body } = await postAskLinear(
    repo,
    number,
    { message, index: index as number },
    env,
    {
      claim: async (key) => prIndex(env).claimWrite(key, Date.now()),
      finish: async (key, sent) => prIndex(env).finishWrite(key, sent, Date.now()),
      readOnly: async () => {
        if (userId) {
          await accountOf(env, userId).linearCannotComment();
        }
      },
    },
  );
  return Response.json(body, { status, headers: { "Cache-Control": "no-store" } });
}

/**
 * The conversation on a GET, with the questions the agent doesn't have yet. A question on a POST is stored and answered
 * `202` at once; the agent gets it from the ask queue's alarm (`ask-queue.ts`), so the phone never waits on GitHub or
 * the agent.
 */
async function askRoute(
  repo: RepoFullName,
  number: number,
  request: Request,
  env: Env,
  context: ExecutionContext,
): Promise<Response> {
  const pr = askPr(repo, number);
  if (request.method !== "POST") {
    try {
      const read = async () => {
        const chat = await askChat(repo, number, env);
        return withQueued(chat, await askQueue(env).readAsks(pr, chat), Date.now());
      };
      // Only a turn on the subscription runs in the queue's object, which then knows when the chat changes.
      if (!onSubscription(env)) {
        return Response.json(await read());
      }
      return await heldAsk(new URL(request.url), {
        now: async () => askQueue(env).askNow(pr),
        chat: read,
        wait: async (seen, ms) => askQueue(env).awaitAsk(pr, seen, ms),
        clock: Date.now,
      });
    } catch (error) {
      const problem = anthropicRunProblem(error) ?? {
        code: "ask_chat_unavailable",
        error: "PR Hub couldn't read this Ask conversation. Try again in a minute.",
      };
      logAiProblem(problem.code, "ask");
      return Response.json(problem, { status: 502 });
    }
  }
  const body = (await bodyOf(request))?.value;
  const input = parseAskInput(body);
  if (!input) {
    const problem = {
      code: "ask_question_invalid",
      error: "PR Hub couldn't read this question. Reopen the PR and try again.",
    };
    logAiProblem(problem.code, "ask");
    return Response.json(problem, { status: 400 });
  }
  const { model, effort } = (body ?? {}) as { model?: unknown; effort?: unknown };
  const chosen = choiceOf("ask", { model, effort }, env, context);
  if (!chosen.ok) {
    return chosen.answer;
  }
  const ref = clientRefOf(body);
  const receipt = ref && `ask:${prId(repo, number)}:${ref}`;
  const question = {
    id: ref ?? crypto.randomUUID(),
    repo,
    number,
    input,
    choice: chosen.choice,
    at: Date.now(),
    error: null,
  };
  const userId = isSet(env.SIGNED_IN_USER_ID) ? env.SIGNED_IN_USER_ID : null;
  return acceptAsk(
    {
      claim: (key) => prIndex(env).claimWrite(key, Date.now()),
      finish: (key, sent) => prIndex(env).finishWrite(key, sent, Date.now()),
      limited: (key) =>
        personLimitAnswer(env, [LimitName.AskQuestionsPerHour, LimitName.AskQuestionsPerDay], key),
      queue: async (stored) => {
        const view = await askQueue(env).queueAsk(stored, pr, userId);
        if (stored) {
          await prIndex(env)
            .markAskChat(prId(repo, number), stored.at)
            .catch(() => console.error("mark ask chat failed"));
        }
        askEvent(stored ? "queued" : "received", question.id, {
          user_id: userId,
          repeat: stored === null,
        });
        return view;
      },
      busy: busyAnswer,
    },
    question,
    receipt,
  );
}

const FEEDBACK_PATH = /^\/feedback(?:\/([^/]+))?$/;

/** `GET /prs/{owner}/{repo}/{n}/summary`: a picker row for any PR, read live, so a typed number shows what it opens. */
async function summaryRoute(repo: RepoFullName, number: number, env: Env): Promise<Response> {
  if (number < 1 || number > MAX_PR_NUMBER) {
    return errorAnswer(404, "not_found", "no such pull request");
  }
  try {
    const summary = await pullRequestSummary(repo, number, env);
    return summary ? Response.json(summary) : errorAnswer(404, "not_found", "no such pull request");
  } catch {
    console.error("summary failed");
    return errorAnswer(502, "github_unavailable", "GitHub could not be asked");
  }
}

async function storedRepoIndex(env: Env): Promise<RepoIndex | null> {
  const stored = await env.DIFFS.get(scopedKey(env, REPOS_KEY));
  const value: unknown = stored ? await stored.json().catch(() => null) : null;
  return isRepoIndex(value) ? value : null;
}

async function refreshRepoIndex(env: Env, now: number): Promise<RepoIndex> {
  const index = await fetchRepoIndex(env, now);
  await env.DIFFS.put(scopedKey(env, REPOS_KEY), JSON.stringify(index), {
    httpMetadata: { contentType: "application/json" },
  });
  return index;
}

/**
 * `GET /repos` (docs/api.md, "Quick jump"). The copy in R2 answers at once; one over six hours old is read
 * again behind the answer, and `?refresh=1` reads it again first, at most every five minutes.
 */
async function reposRoute(
  params: URLSearchParams,
  env: Env,
  context: ExecutionContext,
): Promise<Response> {
  const now = Date.now();
  const index = prIndex(env);
  let current = await storedRepoIndex(env);
  const isForced = params.get("refresh") === "1";
  if (!current || (isForced && (await index.claimRepoRefresh(now, REPOS_FORCED_GAP_MS)))) {
    if (!current) {
      await index.claimRepoRefresh(now, 0);
    }
    try {
      current = await refreshRepoIndex(env, now);
    } catch {
      console.error("repo index failed");
      if (!current) {
        return errorAnswer(502, "github_unavailable", "GitHub could not be asked for the repos");
      }
    }
  } else if (
    now - Date.parse(current.updatedAt) >= REPOS_STALE_MS &&
    (await index.claimRepoRefresh(now, REPOS_RETRY_GAP_MS))
  ) {
    context.waitUntil(refreshRepoIndex(env, now).catch(() => console.error("repo index failed")));
  }
  const listed = new Map(Object.entries(await index.listedCounts()));
  return Response.json(rankRepos(current, listed), { headers: { "Cache-Control": "no-store" } });
}

function pullRequestRoute(
  match: RegExpExecArray,
  params: URLSearchParams,
  request: Request,
  env: Env,
  context: ExecutionContext,
): Promise<Response> {
  const kind = match[4];
  // What a PR's screen reads says what it cost GitHub, so the apps' share of the token's hour can be measured.
  return [
    "detail",
    "diff",
    "file",
    "labels",
    "reviewers",
    "key-lines",
    "rewrite",
    "change-request-check",
  ].includes(kind)
    ? counted(env, (counting) => pullRequestRead(match, params, request, counting, context))
    : pullRequestRead(match, params, request, env, context);
}

function pullRequestRead(
  match: RegExpExecArray,
  params: URLSearchParams,
  request: Request,
  env: Env,
  context: ExecutionContext,
): Promise<Response> {
  const [, owner, name, number, kind] = match;
  const repo = parseRepoFullName(`${owner}/${name}`);
  const pr = Number(number);
  if (!repo) {
    return Promise.resolve(new Response("not found\n", { status: 404 }));
  }
  if (kind === "summary") {
    return summaryRoute(repo, pr, env);
  }
  if (kind === "labels") {
    return request.method === "GET" && pr >= 1 && pr <= MAX_PR_NUMBER
      ? labelsRoute(repo, pr, env)
      : Promise.resolve(new Response("not found\n", { status: 404 }));
  }
  if (kind === "reviewers") {
    return request.method === "GET" && pr >= 1 && pr <= MAX_PR_NUMBER
      ? reviewersRoute(repo, pr, params, env)
      : Promise.resolve(new Response("not found\n", { status: 404 }));
  }
  if (kind === "approval-event") {
    return approvalEvent(repo, pr, request, env);
  }
  if (kind === "write") {
    return request.method === "POST"
      ? write(repo, pr, request, env, context)
      : Promise.resolve(new Response("not found\n", { status: 404 }));
  }
  if (kind === "ask/linear") {
    return request.method === "POST"
      ? askLinearRoute(repo, pr, request, env)
      : Promise.resolve(new Response("not found\n", { status: 404 }));
  }
  if (kind === "ask") {
    return askConfigured(env)
      ? askRoute(repo, pr, request, env, context)
      : Promise.resolve(aiNotConfigured("ask", env, request.method === "GET"));
  }
  if (kind === "key-lines-reviewed") {
    return reviewedRoute(repo, pr, params, request, env);
  }
  if (kind === "key-lines-status") {
    return request.method === "GET" && pr >= 1 && pr <= MAX_PR_NUMBER
      ? keyLinesStatus(repo, pr, params, env)
      : Promise.resolve(new Response("not found\n", { status: 404 }));
  }
  if (kind === "key-lines" || kind === "rewrite") {
    const feature = kind === "rewrite" ? "rewrite" : "key_lines";
    if (!makesAnswers(env)) {
      return Promise.resolve(aiNotConfigured(feature, env));
    }
    return aiRoute(feature, repo, pr, params, env, context);
  }
  if (kind === "change-request-check") {
    if (!makesAnswers(env)) {
      return Promise.resolve(aiNotConfigured("change_request_check", env));
    }
    return changeRequestCheckRoute(repo, pr, params, env, context);
  }
  // R2, then GitHub. No edge cache: it needs a custom domain, and the phone reads each version once and keeps it.
  const waitUntil = (promise: Promise<unknown>) => context.waitUntil(promise);
  if (kind === "diff") {
    const revision = params.get("revision");
    const load = () => liveDiff(repo, pr, env);
    return revision && VERSION.test(revision)
      ? serveVersioned(
          env.DIFFS,
          scopedKey(env, diffKey(repo, pr, revision)),
          revision,
          "text/plain",
          load,
          waitUntil,
        )
      : fetchDiff(repo, pr, env);
  }
  if (kind === "file") {
    return request.method === "GET"
      ? fileRoute(repo, pr, params, env, {
          store: env.DIFFS,
          indexedHead: async () => prIndex(env).headOf(prId(repo, pr)),
          waitUntil,
        })
      : Promise.resolve(new Response("not found\n", { status: 404 }));
  }
  const version = params.get("version");
  const load = () => liveDetail(repo, pr, env);
  return version && VERSION.test(version)
    ? serveVersioned(
        env.DIFFS,
        scopedKey(env, detailKey(repo, pr, version)),
        version,
        "application/json",
        load,
        waitUntil,
      )
    : load().then((live) => live.response);
}

async function deviceRoute(
  pathname: string,
  request: Request,
  env: Env,
  context: ExecutionContext,
): Promise<Response | null> {
  if (pathname === "/device/config" && request.method === "GET") {
    return configRoute(env, context);
  }
  if (request.method === "DELETE" && pathname === "/device/pair") {
    return unpairRoute(request, prIndex(env));
  }
  if (request.method !== "POST") {
    return null;
  }
  if (pathname === "/device/register") {
    return registerRoute(request, prIndex(env));
  }
  if (pathname === "/device/event") {
    return eventRoute(request, prIndex(env));
  }
  if (pathname === "/device/metrics") {
    return metricsRoute(request, env);
  }
  return null;
}

/** Every route behind a bearer, for whoever `env` acts as: the operator, or one signed-in hosted person. */
async function serveAuthorized(
  request: Request,
  env: Env,
  context: ExecutionContext,
): Promise<Response> {
  const { pathname, searchParams } = new URL(request.url);
  if (pathname === "/prs/search" && request.method === "GET") {
    return searchRoute(searchParams, env, context);
  }
  if (pathname === "/prs/search/sync" && request.method === "POST") {
    if (!env.SEARCH_DB) {
      return notConfigured("Search");
    }
    const result = await backfillSearchIndex(env, { force: searchParams.get("force") === "1" });
    return Response.json(result, { headers: { "Cache-Control": "no-store" } });
  }
  if (pathname === "/prs/merged") {
    const kind = searchParams.get("of") === "reviewed" ? "reviewed" : "mine";
    return Response.json({ prs: await mergedPullRequests(env, kind) });
  }
  if (pathname === "/prs") {
    return Response.json(await prIndex(env).rows());
  }
  if (pathname === "/repos" && request.method === "GET") {
    return reposRoute(searchParams, env, context);
  }
  if (pathname === "/tick" && request.method === "POST") {
    await prIndex(env).tick(Date.now());
    return new Response(null, { status: 204 });
  }
  if (pathname === "/push-state") {
    return Response.json(await prIndex(env).pushState());
  }
  if (pathname === "/events") {
    return Response.json(await prIndex(env).events(Number(searchParams.get("limit")) || 200));
  }
  if (pathname === "/github/app-credentials" && request.method === "POST") {
    const stored = await env.DIFFS.get("setup/github-app.json");
    await env.DIFFS.delete("setup/github-app.json");
    return stored ? new Response(stored.body) : new Response("none\n", { status: 404 });
  }
  const device = await deviceRoute(pathname, request, env, context);
  if (device) {
    return device;
  }
  if (pathname === "/feedback/token") {
    return request.method === "POST"
      ? feedbackTokenRoute(env, await githubLogin(env))
      : new Response("method not allowed\n", { status: 405 });
  }
  const feedback = FEEDBACK_PATH.exec(pathname);
  if (feedback) {
    return featureKitConfigured(env)
      ? featureKitRoute(pathname, request, env)
      : notConfigured("Feedback");
  }
  const pullRequest = PULL_REQUEST_PATH.exec(pathname);
  if (pullRequest) {
    return pullRequestRoute(pullRequest, searchParams, request, env, context);
  }
  return new Response("not found\n", { status: 404 });
}

/**
 * The hosted Worker (`hosted.ts`): sign-in routes, then every other route with the signed-in person's session, acting
 * with their token. `GET /device/config` answers a signed-out session too, with `account.state`, so the app can say why.
 */
async function serveHosted(
  request: Request,
  env: Env,
  context: ExecutionContext,
  app: { clientId: string; clientSecret: string },
  principal: { userId: string } | null,
): Promise<Response> {
  const services = servicesOf(env);
  const open = publicHostedRoute(request, env, services, app, (promise) =>
    context.waitUntil(promise),
  );
  if (open) {
    return open;
  }
  if (principal) {
    const serviceAuth = await authenticateService(principal.userId, env, services);
    if ("answer" in serviceAuth) {
      return serviceAuth.answer;
    }
    const { pathname } = new URL(request.url);
    if (pathname === "/prs/states" && request.method === "POST") {
      return statesRoute(request, reviewWeek(serviceAuth.env), (refs, week) =>
        prIndex(serviceAuth.env).states(refs, week),
      );
    }
    return serveAuthorized(request, serviceAuth.env, context);
  }
  const isConfig = new URL(request.url).pathname === "/device/config" && request.method === "GET";
  const auth = await authenticate(request, env, services);
  if ("answer" in auth) {
    const session = auth.session;
    return isConfig && session
      ? configRoute(userEnv(env, { ...session, token: "" }), context, hostedAccountConfig(session))
      : auth.answer;
  }
  if (isConfig) {
    const installations = await configInstallations(request, auth.session, services, (promise) =>
      context.waitUntil(promise),
    );
    return configRoute(auth.env, context, hostedAccountConfig(auth.session, installations));
  }
  return serveAuthorized(request, auth.env, context);
}

export default {
  async fetch(request: Request, env: Env, context: ExecutionContext): Promise<Response> {
    const { pathname } = new URL(request.url);
    const hosted = hostedMode(env);
    const principal = hosted.kind === "on" ? servicePrincipal(request, env) : null;
    if (principal && "answer" in principal) {
      return principal.answer;
    }
    if (pathname === "/") {
      return new Response("hello world\n");
    }
    if (request.method === "GET" || request.method === "HEAD") {
      if (pathname === "/about" || pathname === "/about/") {
        return aboutResponse();
      }
      if (pathname === "/about/worldview" || pathname === "/about/worldview/") {
        return worldviewResponse();
      }
      if (pathname === "/about/status.json") {
        return aboutStatusResponse(env, Date.now());
      }
    }
    if (hosted.kind === "misconfigured") {
      console.error("HOSTED=on without", hosted.missing);
      return Response.json(
        { error: { code: "not_configured", message: "This Worker's hosted mode is not set up." } },
        { status: 503 },
      );
    }
    if (hosted.kind === "on") {
      return serveHosted(request, env, context, hosted.app, principal);
    }
    return serveOwner(request, env, context, false);
  },

  async scheduled(controller: ScheduledController, env: Env): Promise<void> {
    // Hosted: each person's account ticks their own index (`UserAccount.alarm`); there is no one person to poll for.
    if (hostedMode(env).kind === "off") {
      await tickOwnerIndex(env, controller.scheduledTime);
    }
  },
};

/** One person's PRs on their own token: this Worker unhosted, or a host that imports the library (`lib.ts`). */
export function tickOwnerIndex(env: Env, time: number): Promise<void> {
  return prIndex(env).tick(time);
}

/**
 * Every route of a one-person Worker. `isHostAuthorized`: a host that imports the library (`lib.ts`) has checked the
 * caller with its own credentials; the routes that carry their own (webhook, hub, `APP_TOKEN`) still check them.
 */
export async function serveOwner(
  request: Request,
  env: Env,
  context: ExecutionContext,
  isHostAuthorized: boolean,
): Promise<Response> {
  const { pathname, searchParams } = new URL(request.url);
  if (pathname === "/github/webhook" && request.method === "POST") {
    return receiveWebhook(request, env);
  }
  if (pathname === "/github/setup") {
    return createAppPage(request, searchParams, env);
  }
  if (pathname === "/device/pair" && request.method === "POST") {
    return pairRoute(request, env);
  }
  if (pathname === "/github/callback") {
    return finishAppCreation(searchParams, env);
  }
  if (pathname === "/prs/states" && request.method === "POST") {
    return hasToken(request, env.HUB_TOKEN)
      ? statesRoute(request, reviewWeek(env), (refs, week) => prIndex(env).states(refs, week))
      : new Response("unauthorized\n", { status: 401 });
  }
  if (!isHostAuthorized && !(await isAuthorized(request, env))) {
    return new Response("unauthorized\n", { status: 401 });
  }
  const carried = await carryRoute(pathname, request, env);
  return carried ?? serveAuthorized(request, env, context);
}
