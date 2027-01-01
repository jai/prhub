import Anthropic from "@anthropic-ai/sdk";
import { betaZodOutputFormat } from "@anthropic-ai/sdk/helpers/beta/zod";
import { z } from "zod";
import changeRequestCheckPrompt from "../prompts/change-request-check.md";
import keyLinesPrompt from "../prompts/key-lines.md";
import requirementsPrompt from "../prompts/requirements.md";
import rewriteGuidePrompt from "../prompts/rewrite-guide.md";
import rewritePrompt from "../prompts/rewrite.md";
import {
  AI_KEY_REQUIRED,
  checkOnSubscription,
  onApiKey,
  onSubscription,
  runOnSubscription,
} from "./agent-container.ts";
import { AiRefusal } from "./ai-problem.ts";
import { askGitHubReach, askGrant, InstallationTokenRefused } from "./app-token.ts";
import { askInstance } from "./ask-subscription.ts";
import {
  buildChangeRequestPromptInput,
  ChangeRequestCheckAnswerSchema,
  type ChangeRequestCheckResult,
  type EvidenceChangedFile,
  type EvidenceComment,
  type EvidenceCommit,
  type EvidenceReview,
  type EvidenceThread,
  mergeRestReviewCommentsIntoThreads,
  normalizeChangeRequestAnswer,
  prepareDiffForCheck,
  prioritizeChangeRequestPaths,
  type RestPullReviewComment,
  sameLogin,
  splitDiffSections,
} from "./change-request.ts";
import { type Env, githubLogin, isSet } from "./env.ts";
import { fetchCompareDiff, fetchFile, getFromGitHub, graphql, liveDiff } from "./github.ts";
import { isRevisionOf, repoParts, type RepoFullName, type Sha } from "./ids.ts";
import {
  type DiffFile,
  inputFor,
  isGenerated,
  keepReal,
  type KeyLine,
  parseDiff,
  replaceDescription,
  SEVERITIES,
  type Severity,
  writtenDescription,
} from "./key-lines.ts";
import { askBudgetOf, limitsOf } from "./limits.ts";
import { type AiFeature, costCents, type Effort, MODEL_SPECS, type ModelChoice } from "./models.ts";
import { allKeys, askLinear, ticketKeysOf } from "./tickets.ts";
import { executeReadOnlyGitHubApi } from "./write.ts";

const MAX_OUTPUT_TOKENS = 16_000;
const FILES_AT_ONCE = 8;
/** The guide a rewrite follows when `GUIDE_REPO` is unset. Jai's Worker reads his own from a repo each time instead. */
export const BUILT_IN_GUIDE = rewriteGuidePrompt.trim();

const LineNote = {
  path: z.string(),
  line: z.number().int(),
  side: z.enum(["LEFT", "RIGHT"]),
  why: z.string(),
};

const KeyLineItems = z.array(
  z.object({
    ...LineNote,
    kind: z.enum(["decision", "risk", "logic"]),
    severity: z.enum(SEVERITIES).catch(undefined as unknown as Severity),
    suggestedFix: z.string(),
    alternative: z.string().optional(),
    alternativeWhy: z.string().optional(),
  }),
);
const TEST_QUALITIES = ["real", "mirror", "missing", "not_applicable"] as const;
type TestQualityValue = (typeof TEST_QUALITIES)[number];
const SummaryAnswer = z.object({
  risk: z.enum(["low", "medium", "high"]),
  riskWhy: z.string(),
  points: z.array(z.string()),
  bugs: z.array(z.object(LineNote)),
  slop: z.object({ isSlop: z.boolean(), tells: z.array(z.string()) }),
  proof: z.object({ holds: z.boolean(), evidence: z.string() }),
  tests: z.object({
    quality: z.enum(TEST_QUALITIES).catch(undefined as unknown as TestQualityValue),
    evidence: z.string(),
  }),
});
const RequirementsAnswer = z.object({ fits: z.boolean(), gaps: z.array(z.string()) });

/** Key lines and the summary. A PR with one ticket is asked the requirements too (`KeyLinesAnswerWithTicket`). */
const KeyLinesAnswer = z.object({
  items: KeyLineItems,
  summary: SummaryAnswer.extend({ requirements: RequirementsAnswer.optional() }),
});
const KeyLinesAnswerWithTicket = z.object({
  items: KeyLineItems,
  summary: SummaryAnswer.extend({ requirements: RequirementsAnswer }),
});
const KeyLinesAnswerWithoutTicket = z.object({ items: KeyLineItems, summary: SummaryAnswer });

const RewriteAnswer = z.object({ description: z.string() });

/**
 * System prompt for the single-shot key lines pass (`worker/prompts/key-lines.md`): stays declarative and grounded in
 * the diff and changed-file context shown here, without assigning verification homework to the reviewer.
 */
export const KEY_LINES_SYSTEM = keyLinesPrompt.trim();

/** Added to the key lines prompt when the PR names one Linear ticket (`worker/prompts/requirements.md`). */
export const REQUIREMENTS_SYSTEM = requirementsPrompt.trim();

/** System prompt prefix for PR description rewrites (`worker/prompts/rewrite.md`), followed by the writing guide. */
export const REWRITE_SYSTEM = rewritePrompt.trim();

/** System prompt for re-requested change-request checks (`worker/prompts/change-request-check.md`). */
export const CHANGE_REQUEST_CHECK_SYSTEM = changeRequestCheckPrompt.trim();

function client(env: Env): Anthropic {
  return new Anthropic({ apiKey: env.ANTHROPIC_API_KEY });
}

/** Which feature a model call is for. */
interface RunFor {
  feature: AiFeature | "change_request_check";
}

/**
 * A refusal has no parsed answer, so it is said here rather than read as an empty one. Every call, answered or not, is
 * one `ai_run` log line with what it spent, so a key's bill can be traced to a feature.
 */
async function ask<Answer>(
  system: string,
  content: string,
  schema: z.ZodType<Answer>,
  choice: ModelChoice,
  env: Env,
  runFor: RunFor,
): Promise<{ answer: Answer; run: Run }> {
  if (onSubscription(env)) {
    return askOnSubscription(system, content, schema, choice, env, runFor);
  }
  if (!onApiKey(env)) {
    throw new AiRefusal({
      code: "ai_api_key_off",
      error:
        "PR Hub currently accepts only subscription AI for this feature. Contact PR Hub support.",
    });
  }
  if (!isSet(env.ANTHROPIC_API_KEY)) {
    throw new AiRefusal({ code: "anthropic_key_required", error: AI_KEY_REQUIRED });
  }
  const fallback = MODEL_SPECS[choice.model].serverFallback
    ? { betas: ["server-side-fallback-2026-07-01"], fallbacks: "default" as const }
    : {};
  const response = await client(env).beta.messages.parse({
    model: choice.model,
    max_tokens: MAX_OUTPUT_TOKENS,
    ...fallback,
    system,
    messages: [{ role: "user", content }],
    output_config: { format: betaZodOutputFormat(schema), effort: choice.effort },
  });
  const { input_tokens: input, output_tokens: output } = response.usage;
  const tokens = { input, output };
  const run: Run = {
    tokens,
    model: response.model,
    effort: choice.effort,
    costCents: costCents(response.model, tokens),
  };
  console.log("ai_run", {
    ...runFor,
    auth: "api_key",
    harness: "messages_api",
    user_id: env.SIGNED_IN_USER_ID ?? null,
    model: run.model,
    effort: run.effort,
    input_tokens: input,
    output_tokens: output,
    cost_cents: run.costCents,
    stop_reason: response.stop_reason,
  });
  if (response.stop_reason === "refusal") {
    throw new AiRefusal({
      code: "model_refused",
      error: "Claude declined to review this PR. You can still review the diff yourself.",
    });
  }
  if (response.stop_reason === "max_tokens" || !response.parsed_output) {
    throw new AiRefusal({
      code: "model_answer_incomplete",
      error: "Claude's answer was cut off. Try again from the diff.",
    });
  }
  return { answer: response.parsed_output as Answer, run };
}

/** The same answer from the Agent SDK container, on the subscription. Its cost is what the API would have charged. */
async function askOnSubscription<Answer>(
  system: string,
  content: string,
  schema: z.ZodType<Answer>,
  choice: ModelChoice,
  env: Env,
  runFor: RunFor,
): Promise<{ answer: Answer; run: Run }> {
  // Claude Code's validator knows no draft 2020-12 `$schema` URI, so the schema goes without it.
  const { $schema: _draft, ...json } = z.toJSONSchema(schema) as Record<string, unknown>;
  const answer = await runOnSubscription(system, content, json, choice, env);
  const costCents = answer.costUsd === null ? null : Math.round(answer.costUsd * 10_000) / 100;
  const run: Run = { tokens: answer.tokens, model: answer.model, effort: choice.effort, costCents };
  console.log("ai_run", {
    ...runFor,
    auth: "subscription",
    harness: "subscription",
    user_id: env.SIGNED_IN_USER_ID ?? null,
    model: run.model,
    effort: run.effort,
    input_tokens: run.tokens.input,
    output_tokens: run.tokens.output,
    cost_cents: costCents,
  });
  return { answer: schema.parse(answer.output), run };
}

/** What a run spent, kept with its answer, so the cost is measured and not guessed. */
export interface Tokens {
  input: number;
  output: number;
}

/** The model that answered (a refusal fallback can differ from the one asked for), its effort, and the list price. */
export interface Run {
  tokens: Tokens;
  model: string;
  effort: Effort;
  /** Null when the answering model has no price here. */
  costCents: number | null;
}

interface PullFacts {
  title: string;
  body: string;
  branch: string;
}

async function readPull(repo: string, number: number, env: Env): Promise<PullFacts> {
  const response = await getFromGitHub(`/repos/${repo}/pulls/${number}`, env);
  if (!response.ok) {
    throw githubReviewRefusal(response.status);
  }
  const { title, body, head } = (await response.json()) as {
    title: string;
    body: string | null;
    head?: { ref?: string };
  };
  return { title, body: body ?? "", branch: head?.ref ?? "" };
}

function githubReviewRefusal(status: number): AiRefusal {
  if (status === 406) {
    return new AiRefusal({
      code: "github_diff_too_large",
      error:
        "GitHub couldn't provide a diff this large. Split the PR into smaller changes to get an AI summary.",
    });
  }
  if (status === 401 || status === 403 || status === 404) {
    return new AiRefusal({
      code: "github_pr_unavailable",
      error:
        "PR Hub couldn't read this PR on GitHub. Check that you can still open it on GitHub, then reopen it here.",
    });
  }
  return new AiRefusal({
    code: "github_unavailable",
    error: "GitHub couldn't return the PR for review. Wait a minute and reopen the PR.",
  });
}

/** The PR is no longer at the commit a job is for. Its answer would be of another commit's diff. */
export class HeadMoved extends Error {}

/** The diff at `head`. GitHub serves only the PR's current one, so a PR that has moved on has none to give. */
async function readDiff(repo: string, number: number, head: Sha, env: Env): Promise<string> {
  const { response, version } = await liveDiff(repo, number, env);
  if (!response.ok) {
    throw githubReviewRefusal(response.status);
  }
  if (!version) {
    throw new AiRefusal({
      code: "github_diff_head_unknown",
      error: "GitHub didn't identify the commit for this diff. Reopen the PR to try again.",
    });
  }
  if (!isRevisionOf(version, head)) {
    throw new HeadMoved("This PR has moved on to a newer commit. Open it again to see that one.");
  }
  return response.text();
}

/** The changed files at this commit. One that is gone there, or too big for GitHub to send, just has no source. */
async function readSources(
  repo: string,
  head: Sha,
  paths: string[],
  env: Env,
): Promise<Map<string, string>> {
  const sources = new Map<string, string>();
  for (let start = 0; start < paths.length; start += FILES_AT_ONCE) {
    await Promise.all(
      paths.slice(start, start + FILES_AT_ONCE).map(async (path) => {
        const response = await fetchFile(repo, path, head, env);
        if (response.ok) {
          sources.set(path, await response.text());
        }
      }),
    );
  }
  return sources;
}

/**
 * Whether the PR does what its Linear ticket asks. `fits` and `mismatch` (with `gaps`, what it misses) for a PR that
 * names one ticket Linear has; `multiple` for one that names more, which is not checked yet.
 */
export interface Requirements {
  state: "fits" | "mismatch" | "multiple";
  tickets: string[];
  gaps: string[];
}

/** Does this PR do what it set out to, with evidence from the diff. */
export interface Proof {
  holds: boolean;
  evidence: string;
}

/** Are the tests real: do they exercise the change, mirror the code, or are they missing. */
export interface TestQuality {
  quality: "real" | "mirror" | "missing" | "not_applicable";
  evidence: string;
}

/**
 * The PR at a glance: what it does, how risky it is and why, the bugs found, each at its line, whether it meets its
 * ticket, and whether its description reads as AI slop. No `requirements` when the PR names no ticket Linear has, or Linear could not be asked.
 */
export interface PrSummary {
  risk: "low" | "medium" | "high";
  riskWhy: string;
  points: string[];
  bugs: Omit<KeyLine, "kind">[];
  requirements?: Requirements;
  slop: Slop;
  proof?: Proof;
  tests?: TestQuality;
}

/** Whether the PR's title and description read as unedited AI writing, and the tells seen (none when they don't). */
export interface Slop {
  isSlop: boolean;
  tells: string[];
}

export interface KeyLines extends Run {
  items: KeyLine[];
  summary: PrSummary;
  context: number;
  leftOut: string[];
}

/** Short lines, trimmed, none empty, `most` at most. */
function bullets(lines: string[], most: number): string[] {
  return lines
    .map((line) => line.trim())
    .filter(Boolean)
    .slice(0, most);
}

/**
 * The model's summary, kept to what holds: 5 points at most, bugs only at lines the diff shows, and the requirements
 * only when the PR was asked them about its tickets.
 */
export function summaryOf(
  summary: z.infer<typeof KeyLinesAnswer>["summary"],
  files: DiffFile[],
  tickets: PrTickets,
): PrSummary {
  const bugs = keepReal(
    summary.bugs.map((bug) => ({ ...bug, kind: "risk" as const })),
    files,
  ).map(({ kind: _kind, ...bug }) => bug);
  const kept: PrSummary = {
    risk: summary.risk,
    riskWhy: summary.riskWhy.trim(),
    points: bullets(summary.points, 5),
    bugs,
    slop: {
      isSlop: summary.slop.isSlop,
      tells: summary.slop.isSlop ? bullets(summary.slop.tells, 4) : [],
    },
    proof: { holds: summary.proof.holds, evidence: summary.proof.evidence.trim() },
    ...(summary.tests.quality
      ? { tests: { quality: summary.tests.quality, evidence: summary.tests.evidence.trim() } }
      : {}),
  };
  if (tickets.keys.length > 1) {
    return { ...kept, requirements: { state: "multiple", tickets: tickets.keys, gaps: [] } };
  }
  const answer = summary.requirements;
  if (tickets.keys.length === 1 && answer) {
    const state = answer.fits ? "fits" : "mismatch";
    const gaps = answer.fits ? [] : bullets(answer.gaps, 4);
    return { ...kept, requirements: { state, tickets: tickets.keys, gaps } };
  }
  return kept;
}

/** The Linear tickets a PR names that Linear has, each once; `text` is the one ticket's, read whole, when only one. */
export interface PrTickets {
  keys: string[];
  text: string | null;
}

/**
 * The tickets the PR names in its title, branch or description that Linear has, in one call. None without a Linear key,
 * or when Linear does not answer: the summary then says nothing of requirements.
 */
async function readPrTickets(pull: PullFacts, env: Env): Promise<PrTickets> {
  const keys = allKeys(ticketKeysOf(pull.title, pull.branch, pull.body));
  if (keys.length === 0) {
    return { keys: [], text: null };
  }
  const fields = keys.map(
    (key, index) => `t${index}: issue(id: ${JSON.stringify(key)}) { identifier title description }`,
  );
  type Issue = { identifier: string; title: string; description: string | null };
  const answer = await askLinear<Record<string, Issue | null>>(
    `query { ${fields.join("\n")} }`,
    {},
    env,
  );
  const issues = new Map<string, { title: string; description: string | null }>();
  keys.forEach((_key, index) => {
    const issue = answer?.data?.[`t${index}`];
    if (issue && !issues.has(issue.identifier)) {
      issues.set(issue.identifier, issue);
    }
  });
  const found = [...issues.entries()];
  return {
    keys: found.map(([key]) => key),
    text:
      found.length === 1
        ? `${found[0][0]}: ${found[0][1].title}\n\n${found[0][1].description ?? ""}`
        : null,
  };
}

export async function generateKeyLines(
  repo: string,
  number: number,
  head: Sha,
  context: number,
  choice: ModelChoice,
  env: Env,
): Promise<KeyLines> {
  const [pull, diff] = await Promise.all([
    readPull(repo, number, env),
    readDiff(repo, number, head, env),
  ]);
  const files = parseDiff(diff).filter((file) => !isGenerated(file.path));
  const [sources, tickets] = await Promise.all([
    context === 0
      ? new Map<string, string>()
      : readSources(
          repo,
          head,
          files.map((file) => file.path),
          env,
        ),
    readPrTickets(pull, env),
  ]);
  const { input, leftOut } = inputFor(files, sources, context);
  const ticket = tickets.text === null ? "" : `<ticket>\n${tickets.text}\n</ticket>\n`;
  const schema: z.ZodType<z.infer<typeof KeyLinesAnswer>> = ticket
    ? KeyLinesAnswerWithTicket
    : KeyLinesAnswerWithoutTicket;
  const { answer, run } = await ask(
    ticket ? `${KEY_LINES_SYSTEM}\n\n${REQUIREMENTS_SYSTEM}` : KEY_LINES_SYSTEM,
    `<title>${pull.title}</title>\n<description>\n${writtenDescription(pull.body)}\n</description>\n${ticket}${input}`,
    schema,
    choice,
    env,
    { feature: "key_lines" },
  );
  return {
    items: keepReal(answer.items, files).map((item) => {
      const fix = item.suggestedFix?.trim();
      const isDecision = item.kind === "decision";
      const alt = isDecision ? item.alternative?.trim() : undefined;
      const normalizedAlt = alt && /^none\.?$/i.test(alt) ? "none" : alt || undefined;
      return {
        ...item,
        severity: item.severity || undefined,
        suggestedFix: fix || undefined,
        alternative: normalizedAlt,
        alternativeWhy: isDecision ? item.alternativeWhy?.trim() || undefined : undefined,
      };
    }),
    summary: summaryOf(answer.summary, files, tickets),
    context,
    leftOut,
    ...run,
  };
}

/** `owner/repo@ref` (no ref: the default branch), and the paths in it, or null when the built-in guide is the one. */
export function guideSource(
  env: Pick<Env, "GUIDE_REPO" | "GUIDE_FILES">,
): { repo: string; ref: string; paths: string[] } | null {
  const match = /^([\w.-]+\/[\w.-]+)(?:@([\w./-]+))?$/.exec((env.GUIDE_REPO ?? "").trim());
  const paths = (env.GUIDE_FILES ?? "")
    .split(",")
    .map((path) => path.trim())
    .filter(Boolean);
  return isSet(env.GUIDE_REPO) && match && paths.length > 0
    ? { repo: match[1], ref: match[2] ?? "", paths }
    : null;
}

async function readGuide(env: Env): Promise<string> {
  const source = guideSource(env);
  if (!source) {
    return BUILT_IN_GUIDE;
  }
  const pages = await Promise.all(
    source.paths.map(async (path) => {
      const response = await fetchFile(source.repo, path, source.ref, env);
      return response.ok ? response.text() : "";
    }),
  );
  return pages.filter(Boolean).join("\n\n");
}

/** The ticket named at the end of a title. Without a Linear key or an answer, the rewrite goes on without it. */
async function readTicket(title: string, env: Env): Promise<string | null> {
  const id = /\[([A-Z]+-\d+)\]\s*$/.exec(title)?.[1];
  if (!id) {
    return null;
  }
  const answer = await askLinear<{ issue?: { title: string; description: string | null } | null }>(
    "query($id: String!) { issue(id: $id) { title description } }",
    { id },
    env,
  );
  const issue = answer?.data?.issue;
  return issue ? `${issue.title}\n\n${issue.description ?? ""}` : null;
}

export interface Rewrite extends Run {
  body: string;
  hadTicket: boolean;
  leftOut: string[];
}

export async function generateRewrite(
  repo: string,
  number: number,
  head: Sha,
  choice: ModelChoice,
  env: Env,
): Promise<Rewrite> {
  const [pull, diff, guide] = await Promise.all([
    readPull(repo, number, env),
    readDiff(repo, number, head, env),
    readGuide(env),
  ]);
  if (!guide) {
    throw new Error(`Couldn't read the PR writing guide from ${guideSource(env)?.repo}.`);
  }
  const ticket = await readTicket(pull.title, env);
  const files = parseDiff(diff).filter((file) => !isGenerated(file.path));
  const sources = await readSources(
    repo,
    head,
    files.map((file) => file.path),
    env,
  );
  const { input, leftOut } = inputFor(files, sources, 100);
  const system = `${REWRITE_SYSTEM}\n\n${guide}`;
  const content =
    `<title>${pull.title}</title>\n<current>\n${pull.body}\n</current>\n` +
    `${ticket ? `<ticket>\n${ticket}\n</ticket>\n` : ""}${input}`;
  const { answer, run } = await ask(system, content, RewriteAnswer, choice, env, {
    feature: "rewrite",
  });
  return {
    body: replaceDescription(pull.body, answer.description),
    hadTicket: ticket !== null,
    leftOut,
    ...run,
  };
}

const CHANGE_REQUEST_EVIDENCE_QUERY = `query($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      title body headRefOid headRefName baseRefName
      author { login }
      reviews(last: 100) {
        nodes { id state body submittedAt author { login } commit { oid } }
      }
      reviewThreads(last: 100) {
        pageInfo { hasPreviousPage }
        nodes {
          path line originalLine diffSide isResolved isOutdated
          comments(first: 50) {
            pageInfo { hasNextPage }
            nodes {
              body createdAt diffHunk state
              author { login }
              pullRequestReview { id state }
            }
          }
        }
      }
      comments(last: 100) {
        pageInfo { hasPreviousPage }
        nodes { body createdAt author { login } }
      }
      commits(last: 100) {
        nodes {
          commit {
            oid committedDate messageHeadline
            author { name user { login } }
          }
        }
      }
      files(first: 100) {
        totalCount
        nodes { path additions deletions changeType }
      }
    }
  }
}`;

interface ChangeRequestEvidenceQueryData {
  repository?: {
    pullRequest?: {
      title: string;
      body: string | null;
      headRefOid: string;
      headRefName: string;
      baseRefName: string;
      author: { login: string } | null;
      reviews: {
        nodes: {
          id: string;
          state: string;
          body: string;
          submittedAt: string | null;
          author: { login: string } | null;
          commit: { oid: string } | null;
        }[];
      };
      reviewThreads: {
        pageInfo?: { hasPreviousPage?: boolean };
        nodes: {
          path: string;
          line: number | null;
          originalLine: number | null;
          diffSide: string;
          isResolved: boolean;
          isOutdated: boolean;
          comments: {
            pageInfo?: { hasNextPage?: boolean };
            nodes: {
              body: string;
              createdAt: string;
              diffHunk: string | null;
              state?: string;
              author: { login: string } | null;
              pullRequestReview: { id: string; state: string } | null;
            }[];
          };
        }[];
      };
      comments: {
        pageInfo?: { hasPreviousPage?: boolean };
        nodes: { body: string; createdAt: string; author: { login: string } | null }[];
      };
      commits: {
        nodes: {
          commit: {
            oid: string;
            committedDate: string;
            messageHeadline: string;
            author: { name: string | null; user: { login: string } | null } | null;
          };
        }[];
      };
      files?: {
        totalCount?: number;
        nodes: {
          path: string;
          additions: number;
          deletions: number;
          changeType?: string | null;
        }[];
      };
    } | null;
  } | null;
}

const MAX_CHECK_FILES = 16;
const MAX_REST_COMMENT_PAGES = 5;
const AGENT_DIFF_KEPT = 400_000;
const AGENT_PROMPT_DIFF_CHARS = 40_000;
const FALLBACK_PROMPT_DIFF_CHARS = 90_000;

function isTimestampAfter(candidate: string | null | undefined, baseline: string | null): boolean {
  if (!candidate) {
    return false;
  }
  if (!baseline) {
    return true;
  }
  const c = Date.parse(candidate);
  const b = Date.parse(baseline);
  return Number.isFinite(c) && Number.isFinite(b) ? c > b : candidate > baseline;
}

/** Fetches paginated REST pull-request review comments when GraphQL review thread pagination was truncated. */
async function fetchAllRestReviewComments(
  repo: RepoFullName,
  number: number,
  env: Env,
): Promise<RestPullReviewComment[]> {
  const collected: RestPullReviewComment[] = [];
  for (let page = 1; page <= MAX_REST_COMMENT_PAGES; page += 1) {
    const response = await getFromGitHub(
      `/repos/${repo}/pulls/${number}/comments?per_page=100&page=${page}`,
      env,
    );
    if (!response.ok) {
      await response.body?.cancel();
      break;
    }
    const items = (await response.json()) as RestPullReviewComment[];
    if (!Array.isArray(items) || items.length === 0) {
      break;
    }
    collected.push(...items);
    if (items.length < 100) {
      break;
    }
  }
  return collected;
}

/**
 * Evaluates whether commits and comment replies since the viewer's `CHANGES_REQUESTED` review address every requested
 * change. On subscription runs, executes via the read-only tool-equipped `/check` agent with a real checkout at `HEAD`
 * so the model opens and verifies the actual files and tests instead of guessing from a truncated diff. On API-key
 * runs (or if checkout grant is unavailable), falls back to prioritized non-generated diffs and `HEAD` file snapshots.
 */
export async function generateChangeRequestCheck(
  repo: RepoFullName,
  number: number,
  head: Sha,
  checkKey: string,
  requestedChangesAt: string | null,
  reRequestedAt: string | null,
  choice: ModelChoice,
  env: Env,
): Promise<ChangeRequestCheckResult> {
  const { owner, name } = repoParts(repo);
  const [data, reviewer] = await Promise.all([
    graphql<ChangeRequestEvidenceQueryData>(
      CHANGE_REQUEST_EVIDENCE_QUERY,
      { owner, name, number },
      env,
    ),
    githubLogin(env),
  ]);
  const pr = data.repository?.pullRequest;
  if (!pr) {
    throw new Error("GitHub answered 404 for this PR.");
  }
  if (pr.headRefOid !== head) {
    throw new HeadMoved("This PR has moved on to a newer commit.");
  }
  const ownReviews = pr.reviews.nodes.filter(
    (review) => sameLogin(review.author?.login, reviewer) && review.state !== "PENDING",
  );
  // Keep every CHANGES_REQUESTED review after the reviewer's last APPROVED or DISMISSED decision.
  let lastCleared = -1;
  for (let i = 0; i < ownReviews.length; i += 1) {
    if (ownReviews[i]!.state === "APPROVED" || ownReviews[i]!.state === "DISMISSED") {
      lastCleared = i;
    }
  }
  const standingChangeRequests = ownReviews
    .slice(lastCleared + 1)
    .filter((review) => review.state === "CHANGES_REQUESTED");
  const latestChangeRequest = standingChangeRequests.at(-1) ?? null;
  const effectiveRequestedAt = requestedChangesAt ?? latestChangeRequest?.submittedAt ?? null;
  const reviewCommitOid = latestChangeRequest?.commit?.oid ?? null;
  const changeRequestIds = new Set(standingChangeRequests.map((review) => review.id));

  const changeRequestReviews: EvidenceReview[] = standingChangeRequests.map((review) => ({
    id: review.id,
    body: review.body,
    submittedAt: review.submittedAt,
    commitOid: review.commit?.oid ?? null,
  }));

  const toEvidenceThread = (
    thread: ChangeRequestEvidenceQueryData["repository"] extends infer R
      ? R extends { pullRequest?: { reviewThreads: { nodes: (infer T)[] } } | null }
        ? T
        : never
      : never,
  ): EvidenceThread | null => {
    const posted = thread.comments.nodes.filter((comment) => comment.state !== "PENDING");
    if (posted.length === 0) {
      return null;
    }
    return {
      path: thread.path,
      line: thread.line,
      originalLine: thread.originalLine,
      diffSide: thread.diffSide,
      isResolved: thread.isResolved,
      isOutdated: thread.isOutdated,
      comments: posted.map((comment) => ({
        author: comment.author?.login ?? "ghost",
        body: comment.body,
        createdAt: comment.createdAt,
        diffHunk: comment.diffHunk,
        reviewId: comment.pullRequestReview?.id ?? null,
        reviewState: comment.pullRequestReview?.state ?? null,
      })),
    };
  };

  let threads: EvidenceThread[] = [];
  const nonReviewerThreads: EvidenceThread[] = [];
  for (const thread of pr.reviewThreads.nodes) {
    const formatted = toEvidenceThread(thread);
    if (!formatted) {
      continue;
    }
    const involvesReviewer = formatted.comments.some(
      (comment) =>
        sameLogin(comment.author, reviewer) ||
        (comment.reviewId !== null && changeRequestIds.has(comment.reviewId)),
    );
    if (involvesReviewer) {
      threads.push(formatted);
    } else {
      nonReviewerThreads.push(formatted);
    }
  }

  const hasMoreReviewThreads = Boolean(pr.reviewThreads.pageInfo?.hasPreviousPage);
  const hasMoreThreadComments = pr.reviewThreads.nodes.some((thread) =>
    Boolean(thread.comments.pageInfo?.hasNextPage),
  );
  if (hasMoreReviewThreads || hasMoreThreadComments) {
    const restComments = await fetchAllRestReviewComments(repo, number, env).catch(() => []);
    if (restComments.length > 0) {
      threads = mergeRestReviewCommentsIntoThreads(threads, restComments, reviewer);
    }
  }

  const otherThreads =
    threads.length === 0 && changeRequestReviews.some((review) => review.body.trim().length > 0)
      ? [...nonReviewerThreads]
          .sort((a, b) => Number(a.isResolved) - Number(b.isResolved))
          .slice(0, 20)
      : [];

  // Include both PR issue comments and non-empty submitted review bodies posted since the change request.
  const reviewBodyComments: EvidenceComment[] = pr.reviews.nodes
    .filter(
      (review) =>
        review.state !== "PENDING" &&
        !changeRequestIds.has(review.id) &&
        review.body.trim().length > 0 &&
        isTimestampAfter(review.submittedAt, effectiveRequestedAt),
    )
    .map((review) => ({
      author: review.author?.login ?? "ghost",
      body: `[${review.state} review] ${review.body.trim()}`,
      createdAt: review.submittedAt ?? "",
    }));

  const commentsSinceReview: EvidenceComment[] = [
    ...pr.comments.nodes
      .filter((comment) => isTimestampAfter(comment.createdAt, effectiveRequestedAt))
      .map((comment) => ({
        author: comment.author?.login ?? "ghost",
        body: comment.body,
        createdAt: comment.createdAt,
      })),
    ...reviewBodyComments,
  ].sort((a, b) => a.createdAt.localeCompare(b.createdAt));

  const allCommits = pr.commits.nodes.map(({ commit }) => commit);
  const reviewCommitIndex = reviewCommitOid
    ? allCommits.findIndex((commit) => commit.oid.toLowerCase() === reviewCommitOid.toLowerCase())
    : -1;
  const recentCommits =
    reviewCommitIndex >= 0
      ? allCommits.slice(reviewCommitIndex + 1)
      : allCommits.filter((commit) => isTimestampAfter(commit.committedDate, effectiveRequestedAt));
  const commitsSinceReview: EvidenceCommit[] = recentCommits.map((commit) => ({
    oid: commit.oid,
    committedDate: commit.committedDate,
    messageHeadline: commit.messageHeadline,
    author: commit.author?.user?.login ?? commit.author?.name ?? "unknown",
  }));

  const changedFiles: EvidenceChangedFile[] = (pr.files?.nodes ?? []).map((file) => ({
    path: file.path,
    additions: file.additions,
    deletions: file.deletions,
    changeType: file.changeType ?? null,
  }));

  const unchangedHead = Boolean(
    reviewCommitOid && reviewCommitOid.toLowerCase() === head.toLowerCase(),
  );
  const [rawCompareDiff, rawFullPrDiff] = await Promise.all([
    !unchangedHead && reviewCommitOid
      ? fetchCompareDiff(repo, reviewCommitOid, head, env)
          .then(async (compared) => {
            if (compared.ok) {
              return await compared.text();
            }
            await compared.body?.cancel();
            return null;
          })
          .catch(() => null)
      : Promise.resolve<string | null>(null),
    readDiff(repo, number, head, env).catch((error) => {
      if (error instanceof HeadMoved) {
        throw error;
      }
      return null;
    }),
  ]);

  const threadPaths = [...new Set(threads.map((thread) => thread.path))];
  const fullDiffPaths = rawFullPrDiff
    ? splitDiffSections(rawFullPrDiff).map((section) => section.path)
    : [];
  const allPrPaths = [...new Set([...changedFiles.map((file) => file.path), ...fullDiffPaths])];
  const prFilesComplete =
    (pr.files !== undefined &&
      (pr.files.totalCount ?? changedFiles.length) <= changedFiles.length) ||
    fullDiffPaths.length > 0;
  const allowedComparePaths =
    prFilesComplete && allPrPaths.length > 0 ? new Set([...allPrPaths, ...threadPaths]) : null;
  const reviewTexts = [
    ...changeRequestReviews.map((review) => review.body),
    ...threads.flatMap((thread) => thread.comments.map((comment) => comment.body)),
  ];
  const priorityPaths = prioritizeChangeRequestPaths({
    threadPaths,
    prPaths: allPrPaths,
    reviewTexts,
  });

  const preparedFullDiff = rawFullPrDiff
    ? prepareDiffForCheck(rawFullPrDiff, { priorityPaths, maxChars: AGENT_DIFF_KEPT })
    : null;
  const preparedCompareForAgent =
    rawCompareDiff !== null
      ? prepareDiffForCheck(rawCompareDiff, {
          allowedPaths: allowedComparePaths,
          priorityPaths,
          maxChars: AGENT_DIFF_KEPT,
        })
      : null;

  let diffSource: "compare" | "unchanged_head" | "full_pr_diff_fallback" | "unavailable" =
    "unavailable";
  let rawSelectedDiff = "";
  let selectedAllowedPaths: ReadonlySet<string> | null = null;
  if (unchangedHead) {
    diffSource = "unchanged_head";
  } else if (preparedCompareForAgent && preparedCompareForAgent.text.trim().length > 0) {
    diffSource = "compare";
    rawSelectedDiff = rawCompareDiff!;
    selectedAllowedPaths = allowedComparePaths;
  } else if (preparedFullDiff && preparedFullDiff.text.trim().length > 0) {
    diffSource = "full_pr_diff_fallback";
    rawSelectedDiff = rawFullPrDiff!;
  }

  const baseEvidence = {
    repo,
    number,
    title: pr.title,
    body: pr.body ?? "",
    author: pr.author?.login ?? "ghost",
    reviewer,
    head,
    base: pr.baseRefName,
    headBranch: pr.headRefName,
    requestedChangesAt: effectiveRequestedAt,
    reRequestedAt,
    changeRequestReviews,
    threads,
    otherThreads,
    commentsSinceReview,
    commitsSinceReview,
    changedFiles,
    diffSource,
    hasMoreComments: Boolean(pr.comments.pageInfo?.hasPreviousPage),
    hasMoreReviewThreads: hasMoreReviewThreads || hasMoreThreadComments,
  };

  let answer: z.infer<typeof ChangeRequestCheckAnswerSchema>;
  let run: Run;

  // Prefer the real tool-equipped `/check` agent on subscription so Claude reads actual files and tests at `HEAD`.
  let ranWithTools = false;
  if (onSubscription(env)) {
    let grant: Awaited<ReturnType<typeof askGrant>> | null = null;
    try {
      grant = await askGrant(repo, number, env);
    } catch (error) {
      if (!(error instanceof InstallationTokenRefused)) {
        throw error;
      }
      console.warn("change_request_check_grant_fallback", {
        status: error.status,
      });
    }
    if (grant) {
      const readOnly = grant.readOnly ?? askGitHubReach(env) !== "none";
      const promptDiff = rawSelectedDiff
        ? prepareDiffForCheck(rawSelectedDiff, {
            allowedPaths: selectedAllowedPaths,
            priorityPaths,
            maxChars: AGENT_PROMPT_DIFF_CHARS,
          })
        : null;
      const compareDiffForCheckout =
        diffSource === "compare" ? (preparedCompareForAgent?.text ?? "") : "";
      const promptInput = buildChangeRequestPromptInput({
        ...baseEvidence,
        diffText: promptDiff?.text ?? "",
        omittedDiffPaths: promptDiff?.omittedPaths ?? [],
        currentFiles: new Map<string, string>(),
        toolMode: true,
        hasCompareDiff: compareDiffForCheckout.length > 0,
      });
      const { $schema: _draft, ...json } = z.toJSONSchema(ChangeRequestCheckAnswerSchema) as Record<
        string,
        unknown
      >;
      const checked = await checkOnSubscription(
        {
          system: CHANGE_REQUEST_CHECK_SYSTEM,
          prompt: promptInput,
          schema: json,
          instance: askInstance(env),
          scope: env.SIGNED_IN_USER_ID ?? "self",
          repo,
          number,
          head,
          token: grant.token,
          readOnly,
          reachable: grant.repos,
          diff: preparedFullDiff?.text ?? "",
          compareDiff: compareDiffForCheckout || undefined,
          budgetUsd: askBudgetOf(limitsOf(env)) / 100,
          githubRead: readOnly ? undefined : (asked) => executeReadOnlyGitHubApi(asked, env),
        },
        choice,
        env,
      );
      const spentCents =
        checked.costUsd === null ? null : Math.round(checked.costUsd * 10_000) / 100;
      run = {
        tokens: checked.tokens,
        model: checked.model,
        effort: choice.effort,
        costCents: spentCents,
      };
      console.log("ai_run", {
        feature: "change_request_check",
        auth: "subscription",
        mode: "agent",
        user_id: env.SIGNED_IN_USER_ID ?? null,
        model: run.model,
        effort: run.effort,
        input_tokens: run.tokens.input,
        output_tokens: run.tokens.output,
        cost_cents: spentCents,
        read_only: readOnly,
        tools: checked.tools ?? null,
      });
      answer = ChangeRequestCheckAnswerSchema.parse(checked.output);
      ranWithTools = true;
    }
  }

  if (!ranWithTools) {
    const promptDiff = rawSelectedDiff
      ? prepareDiffForCheck(rawSelectedDiff, {
          allowedPaths: selectedAllowedPaths,
          priorityPaths,
          maxChars: FALLBACK_PROMPT_DIFF_CHARS,
        })
      : null;
    const filesToRead = priorityPaths.slice(0, MAX_CHECK_FILES);
    const currentFiles =
      filesToRead.length > 0
        ? await readSources(repo, head, filesToRead, env)
        : new Map<string, string>();
    const promptInput = buildChangeRequestPromptInput({
      ...baseEvidence,
      diffText: promptDiff?.text ?? "",
      omittedDiffPaths: promptDiff?.omittedPaths ?? [],
      currentFiles,
      toolMode: false,
    });
    const asked = await ask(
      CHANGE_REQUEST_CHECK_SYSTEM,
      promptInput,
      ChangeRequestCheckAnswerSchema,
      choice,
      env,
      { feature: "change_request_check" },
    );
    answer = asked.answer;
    run = asked.run;
  }

  const normalized = normalizeChangeRequestAnswer(answer!);
  return {
    ...normalized,
    checkedAt: new Date().toISOString(),
    head,
    checkKey,
    requestedChangesAt: effectiveRequestedAt,
    reRequestedAt,
    ...run!,
  };
}
