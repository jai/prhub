// AI on a subscription (docs/api.md, "AI on a subscription"): key lines and rewrites run in a container with the Claude
// Agent SDK (`agent/`), signed in with CLAUDE_CODE_OAUTH_TOKEN, instead of on an API key.
import { scrubbed } from "./ask-trace.ts";
import { type Env, isSet } from "./env.ts";
import type { Effort, ModelChoice } from "./models.ts";

/**
 * The subscription's Claude accounts: `CLAUDE_CODE_OAUTH_TOKEN` holds one token, or several separated by commas or new
 * lines. The container reads the same secret and runs each turn on the account the Worker names (`account`, an index).
 */
export function subscriptionAccounts(env: Pick<Env, "CLAUDE_CODE_OAUTH_TOKEN">): number {
  return (env.CLAUDE_CODE_OAUTH_TOKEN ?? "").split(/[\s,]+/).filter(Boolean).length;
}

/** What Claude Code says when an account can't run now: its usage limit, or a token it no longer takes. */
export const ACCOUNT_SPENT =
  /hit your .*limit|usage limit|weekly limit|limit reached|resets .*\(UTC\)|rate.?limit|\b429\b|credit balance|invalid.*(token|api key)|oauth token|authentication|\b401\b/i;

/** The account the next run starts on, in this isolate: one that hit its limit is passed over until the rest have too. */
let currentAccount = 0;

/** For tests: start again on the first account. */
export function resetAccounts(): void {
  currentAccount = 0;
}

/** Whether AI runs on the subscription: a token, and the container to run it in. */
export function onSubscription(env: Pick<Env, "CLAUDE_CODE_OAUTH_TOKEN" | "AGENT">): boolean {
  return isSet(env.CLAUDE_CODE_OAUTH_TOKEN) && env.AGENT !== undefined;
}

/** Whether key lines and rewrites can run at all: on the subscription, or on an API key. */
export function makesAnswers(
  env: Pick<Env, "CLAUDE_CODE_OAUTH_TOKEN" | "AGENT" | "ANTHROPIC_API_KEY" | "AI_ON_API_KEY">,
): boolean {
  return onSubscription(env) || (onApiKey(env) && isSet(env.ANTHROPIC_API_KEY));
}

/** Whether AI may run on an Anthropic API key at all: off unless `AI_ON_API_KEY` is `on`, while AI is on the subscription. */
export function onApiKey(env: Pick<Env, "AI_ON_API_KEY">): boolean {
  return env.AI_ON_API_KEY?.trim() === "on";
}

export const AI_KEY_REQUIRED = "Add your Anthropic API key in Settings > AI.";

export interface AgentAnswer {
  output: unknown;
  model: string;
  tokens: { input: number; output: number };
  /** What the run would have cost on the API; the subscription is billed by plan, not by run. */
  costUsd: number | null;
  /** Tools initialized on tool-equipped `/check` runs. */
  tools?: string[];
}

type ContainerAnswer = Partial<AgentAnswer> & { error?: string; subtype?: string };

/** Tries a run takes before it fails: a container that is starting, stopping or full answers without JSON. */
export const CONTAINER_TRIES = 4;
const RETRY_AFTER_MS = 5_000;

/** Cloudflare and Claude Code can append request details to failures. Log only the class. */
export function containerFailureKind(error: unknown): string {
  const message = error instanceof Error ? error.message : String(error);
  const exit = /\b(?:exit code|exited with code):?\s*(-?\d{1,3})\b/i.exec(message);
  if (exit) {
    return `exit_${exit[1]}`;
  }
  if (/failed to verify port \d+ is available after \d+ms|port timeout/i.test(message)) {
    return "port_timeout";
  }
  if (/no container instance/i.test(message)) {
    return "no_instance";
  }
  return "other";
}

const pause = (ms: number) => new Promise<void>((resolve) => setTimeout(resolve, ms));

/**
 * The container's JSON answer, on the subscription's accounts in turn: a run that one account can't make (its limit, a
 * token it no longer takes, `ACCOUNT_SPENT`) goes again on the next, until each has been tried once. The account that
 * answered is where the next run starts.
 */
export async function askContainer<Answer extends { error?: string }>(
  path: "/run" | "/ask" | "/check",
  body: Record<string, unknown>,
  env: Pick<Env, "AGENT" | "CLAUDE_CODE_OAUTH_TOKEN">,
  wait: (ms: number) => Promise<void> = pause,
  instance = "ai",
  doing?: (activity: string) => void,
  needs?: Needs | NeedHandlers,
): Promise<Answer> {
  const accounts = Math.max(1, subscriptionAccounts(env));
  const first = currentAccount % accounts;
  let answer = { error: "No account answered." } as Answer;
  for (let tried = 0; tried < accounts; tried++) {
    const account = (first + tried) % accounts;
    answer = await onContainer<Answer>(
      path,
      JSON.stringify({ ...body, account, ...(doing || needs ? { progress: true } : {}) }),
      env.AGENT!,
      wait,
      instance,
      doing,
      needs,
    );
    if (!answer.error || !ACCOUNT_SPENT.test(answer.error)) {
      currentAccount = account;
      return answer;
    }
    console.warn("agent_account_spent", {
      kind: containerFailureKind(answer.error),
      account,
      of: accounts,
      path,
    });
    currentAccount = account + 1;
  }
  return answer;
}

const ACTIVITY_LENGTH = 80;

/**
 * What a turn's tools may ask of the Worker while the turn runs: operations that need credentials the container never
 * holds (Linear key, owner GitHub token). The container asks in a line of its answer (`{"need": {"id", "linear" |
 * "github" | "github_act": {…}}}`), and the Worker answers with `POST /reply` to the same container.
 */
export type Needs = (asked: unknown) => Promise<{ text: string; isError: boolean }>;

export interface NeedHandlers {
  linear?: Needs;
  github?: Needs;
  github_act?: Needs;
}

export interface NeedLine {
  id: string;
  linear?: unknown;
  github?: unknown;
  github_act?: unknown;
}

/** A line's need, `{id, linear | github | github_act}`; null for any other line. */
function needIn(line: string): NeedLine | null {
  try {
    const { need } = JSON.parse(line) as {
      need?: { id?: unknown; linear?: unknown; github?: unknown; github_act?: unknown };
    };
    if (!need || typeof need.id !== "string") {
      return null;
    }
    if ("github" in need && need.github !== undefined) {
      return { id: need.id, github: need.github };
    }
    if ("github_act" in need && need.github_act !== undefined) {
      return { id: need.id, github_act: need.github_act };
    }
    return { id: need.id, linear: need.linear };
  } catch {
    return null;
  }
}

/**
 * The answer's text. A container asked for `progress` answers in lines (`application/x-ndjson`): `{"activity"}` as the
 * agent works, the answer last. One from before that answers the JSON alone.
 */
export async function answerText(
  response: Response,
  doing?: (activity: string) => void,
  /** Told each need as its line comes; the turn's lines are read on meanwhile. */
  need?: (asked: NeedLine) => void,
): Promise<string> {
  if (!response.headers.get("content-type")?.startsWith("application/x-ndjson") || !response.body) {
    return response.text();
  }
  let rest = "";
  const hear = (line: string) => {
    const asked = needIn(line);
    if (asked) {
      need?.(asked);
      return true;
    }
    const said = activityIn(line);
    if (said === null) {
      return false;
    }
    doing?.(said);
    return true;
  };
  for await (const chunk of response.body.pipeThrough(new TextDecoderStream())) {
    const lines = (rest + chunk).split("\n");
    rest = lines.pop() ?? "";
    for (const line of lines) {
      if (!hear(line)) {
        return line;
      }
    }
  }
  return hear(rest) ? "" : rest;
}

/** A line's activity; null for the answer's own line. */
function activityIn(line: string): string | null {
  try {
    const { activity } = JSON.parse(line) as { activity?: unknown };
    return typeof activity === "string" ? scrubbed(activity).slice(0, ACTIVITY_LENGTH) : null;
  } catch {
    return null;
  }
}

function dispatchNeed(
  asked: NeedLine,
  needs: Needs | NeedHandlers,
): Promise<{ text: string; isError: boolean }> {
  if (typeof needs === "function") {
    return needs(asked.linear).catch(() => ({ text: "Linear could not be read.", isError: true }));
  }
  if ("github" in asked && asked.github !== undefined) {
    return needs.github
      ? needs.github(asked.github).catch(() => ({
          text: "GitHub API request failed in the Worker.",
          isError: true,
        }))
      : Promise.resolve({ text: "GitHub API is not enabled on this Worker.", isError: true });
  }
  if ("github_act" in asked && asked.github_act !== undefined) {
    return needs.github_act
      ? needs.github_act(asked.github_act).catch(() => ({
          text: "GitHub action failed in the Worker.",
          isError: true,
        }))
      : Promise.resolve({ text: "GitHub actions are not enabled on this Worker.", isError: true });
  }
  return needs.linear
    ? needs.linear(asked.linear).catch(() => ({ text: "Linear could not be read.", isError: true }))
    : Promise.resolve({ text: "Linear is not enabled on this Worker.", isError: true });
}

/**
 * One run's JSON answer. Cloudflare's own words when no instance is ready, and a run whose Claude Code was stopped
 * under it (exit 143), go again after a pause, up to `CONTAINER_TRIES` tries.
 */
async function onContainer<Answer extends { error?: string }>(
  path: "/run" | "/ask" | "/check",
  body: string,
  agent: NonNullable<Env["AGENT"]>,
  wait: (ms: number) => Promise<void>,
  instance: string,
  doing?: (activity: string) => void,
  needs?: Needs | NeedHandlers,
): Promise<Answer> {
  let failure = "";
  for (let tryNumber = 1; tryNumber <= CONTAINER_TRIES; tryNumber++) {
    let response: Response;
    let text: string;
    try {
      const container = agent.get(agent.idFromName(instance));
      response = await container.fetch(`http://agent${path}`, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body,
      });
      text = await answerText(
        response,
        doing,
        needs &&
          ((asked) => {
            // Answered beside the turn, which waits on it: a call that fails is told as one, never left hanging.
            void dispatchNeed(asked, needs)
              .then((result) =>
                container.fetch("http://agent/reply", {
                  method: "POST",
                  headers: { "content-type": "application/json" },
                  body: JSON.stringify({ id: asked.id, ...result }),
                }),
              )
              .then((replied) => replied.body?.cancel())
              .catch(() => {});
          }),
      );
    } catch (error) {
      // The container went away mid-run, as a deploy replaces it: the run goes again in a new one.
      failure = String(error instanceof Error ? error.message : error);
      if (tryNumber < CONTAINER_TRIES) {
        await wait(RETRY_AFTER_MS);
      }
      continue;
    }
    let answer: Answer | null = null;
    try {
      answer = JSON.parse(text) as Answer;
    } catch {
      failure = text.slice(0, 200) || `HTTP ${response.status}`;
    }
    if (answer && !(answer.error ?? "").includes("code 143")) {
      return answer;
    }
    failure = answer?.error ?? failure;
    if (tryNumber < CONTAINER_TRIES) {
      await wait(RETRY_AFTER_MS);
    }
  }
  return { error: failure } as Answer;
}

/** One structured answer from the container. Throws with the container's own words when it fails. */
export async function runOnSubscription(
  system: string,
  prompt: string,
  schema: Record<string, unknown>,
  choice: ModelChoice,
  env: Env,
  wait = pause,
): Promise<AgentAnswer> {
  const body = {
    system,
    prompt,
    model: choice.model,
    effort: choice.effort satisfies Effort,
    schema,
  };
  const answer = await askContainer<ContainerAnswer>("/run", body, env, wait);
  if (answer.error) {
    console.error("agent_container_failed", {
      kind: containerFailureKind(answer.error),
      path: "/run",
      model: choice.model,
    });
    throw new Error(`The AI container failed: ${scrubbed(answer.error)}`);
  }
  if (answer.subtype !== "success" || answer.output === null || answer.output === undefined) {
    throw new Error("The model's answer was cut off.");
  }
  return answer as AgentAnswer;
}

export interface AgentCheckRequest {
  system: string;
  prompt: string;
  schema: Record<string, unknown>;
  instance: string;
  scope: string;
  repo: string;
  number: number;
  head: string;
  token: string;
  readOnly: boolean;
  reachable: string[] | null;
  diff: string;
  compareDiff?: string;
  budgetUsd?: number;
  githubRead?: Needs;
}

const CHECK_SUBTYPE_ERRORS: Record<string, string> = {
  error_max_turns: "The check stopped after reaching its step limit.",
  error_max_budget_usd: "The check reached its spending limit.",
  error_max_structured_output_retries: "The model did not produce a valid structured verdict.",
};

/**
 * One read-only, tool-equipped structured check from the container (`/check`), run in the user's own checkout
 * instance (`ask:<user>`) so one person's checkouts are never shared across users.
 */
export async function checkOnSubscription(
  request: AgentCheckRequest,
  choice: ModelChoice,
  env: Env,
  wait = pause,
): Promise<AgentAnswer> {
  const body: Record<string, unknown> = {
    system: request.system,
    prompt: request.prompt,
    model: choice.model,
    effort: choice.effort satisfies Effort,
    schema: request.schema,
    scope: request.scope,
    repo: request.repo,
    number: request.number,
    head: request.head,
    token: request.token,
    readOnly: request.readOnly,
    reachable: request.reachable,
    diff: request.diff,
    ...(request.compareDiff ? { compareDiff: request.compareDiff } : {}),
    ...(request.budgetUsd !== undefined ? { budgetUsd: request.budgetUsd } : {}),
    ...(request.githubRead ? { githubRead: true } : {}),
  };
  const answer = await askContainer<ContainerAnswer>(
    "/check",
    body,
    env,
    wait,
    request.instance,
    undefined,
    request.githubRead ? { github: request.githubRead } : undefined,
  );
  if (answer.error) {
    console.error("agent_container_failed", {
      kind: containerFailureKind(answer.error),
      path: "/check",
      model: choice.model,
    });
    throw new Error(`The AI container failed: ${scrubbed(answer.error, [request.token])}`);
  }
  if (answer.subtype !== "success" || answer.output === null || answer.output === undefined) {
    throw new Error(
      CHECK_SUBTYPE_ERRORS[answer.subtype ?? ""] ?? "The model's answer was cut off.",
    );
  }
  return answer as AgentAnswer;
}
