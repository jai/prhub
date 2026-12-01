import Anthropic from "@anthropic-ai/sdk";
import { betaZodOutputFormat } from "@anthropic-ai/sdk/helpers/beta/zod";
import { z } from "zod";
import keyLinesPrompt from "../prompts/key-lines.md";
import requirementsPrompt from "../prompts/requirements.md";
import rewriteGuidePrompt from "../prompts/rewrite-guide.md";
import rewritePrompt from "../prompts/rewrite.md";
import { onApiKey, onSubscription, runOnSubscription } from "./agent-container.ts";
import { type Env, isSet } from "./env.ts";
import { fetchFile, getFromGitHub, liveDiff } from "./github.ts";
import { isRevisionOf, type Sha } from "./ids.ts";
import {
  type DiffFile,
  inputFor,
  isGenerated,
  keepReal,
  type KeyLine,
  parseDiff,
  replaceDescription,
  writtenDescription,
} from "./key-lines.ts";
import { type AiFeature, costCents, type Effort, MODEL_SPECS, type ModelChoice } from "./models.ts";
import { allKeys, askLinear, ticketKeysOf } from "./tickets.ts";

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
  z.object({ ...LineNote, kind: z.enum(["decision", "risk", "logic"]) }),
);
const SummaryAnswer = z.object({
  risk: z.enum(["low", "medium", "high"]),
  riskWhy: z.string(),
  points: z.array(z.string()),
  bugs: z.array(z.object(LineNote)),
  slop: z.object({ isSlop: z.boolean(), tells: z.array(z.string()) }),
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

function client(env: Env): Anthropic {
  return new Anthropic({ apiKey: env.ANTHROPIC_API_KEY });
}

/** Which feature a model call is for, and on which PR: the `ai_run` log line says so. */
interface RunFor {
  feature: AiFeature;
  repo: string;
  number: number;
}

/**
 * A refusal has no parsed answer, so it is said here rather than read as an empty one. Every call, answered or not, is
 * one `ai_run` log line with what it spent, so a key's bill can be traced to a feature and a PR.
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
    throw new Error("AI runs on the subscription alone for now, and this account has none.");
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
    user_id: env.SIGNED_IN_USER_ID ?? null,
    model: run.model,
    effort: run.effort,
    input_tokens: input,
    output_tokens: output,
    cost_cents: run.costCents,
    stop_reason: response.stop_reason,
  });
  if (response.stop_reason === "refusal") {
    throw new Error(
      `The model declined this PR (${response.stop_details?.category ?? "no reason given"}).`,
    );
  }
  if (response.stop_reason === "max_tokens" || !response.parsed_output) {
    throw new Error("The model's answer was cut off.");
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
    throw new Error(`GitHub answered ${response.status} for this PR.`);
  }
  const { title, body, head } = (await response.json()) as {
    title: string;
    body: string | null;
    head?: { ref?: string };
  };
  return { title, body: body ?? "", branch: head?.ref ?? "" };
}

/** The PR is no longer at the commit a job is for. Its answer would be of another commit's diff. */
export class HeadMoved extends Error {}

/** The diff at `head`. GitHub serves only the PR's current one, so a PR that has moved on has none to give. */
async function readDiff(repo: string, number: number, head: Sha, env: Env): Promise<string> {
  const { response, version } = await liveDiff(repo, number, env);
  if (!response.ok) {
    throw new Error(
      response.status === 406
        ? "GitHub won't supply a diff this big."
        : `GitHub answered ${response.status}.`,
    );
  }
  if (!version) {
    throw new Error("GitHub didn't say which commit the diff is of.");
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
    { feature: "key_lines", repo, number },
  );
  return {
    items: keepReal(answer.items, files),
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
    repo,
    number,
  });
  return {
    body: replaceDescription(pull.body, answer.description),
    hadTicket: ticket !== null,
    leftOut,
    ...run,
  };
}
