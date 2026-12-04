/** What Jai asks about a PR and what comes back, as the phone shows it. Nothing here calls anything. */
import { type Env, scopedKey } from "./env.ts";
import type { RepoFullName, Sha } from "./ids.ts";
import type { LinearMention, LinearProposal, LinearSession } from "./linear-act.ts";

/** Where a PR's Ask session is named: under `users/<id>/` for a hosted person, so nobody else's chat can find it. */
export function askRecordKey(
  repo: RepoFullName,
  number: number,
  env: Pick<Env, "SIGNED_IN_USER_ID">,
): string {
  return scopedKey(env, `ask/${repo}/${number}.json`);
}

export interface AskAnchor {
  path: string;
  line: number;
  side: "LEFT" | "RIGHT";
  code?: string;
}

export interface AskInput {
  question: string;
  head: Sha;
  anchor: AskAnchor | null;
  autoApprove?: boolean;
}

/** True when the reviewer explicitly asked to save a draft only, keeping `draft_review` available even with Auto-approve on. */
export function wantsDraftOnly(question: string): boolean {
  return /\b(?:save\s+(?:it\s+|this\s+)?as\s+(?:a\s+)?draft\s+only|draft\s+only|as\s+(?:a\s+)?draft\s+only|only\s+(?:a\s+|as\s+a\s+)?draft)\b/i.test(
    question,
  );
}

/** A line comment of a drafted review, on a line the PR's diff shows. */
export interface AskDraftComment {
  path: string;
  line: number;
  side: "LEFT" | "RIGHT";
  body: string;
}

/**
 * A review the agent drafted when asked (`draft_review` in `agent/read-tools.mjs`). Nothing posts it: the phone shows it
 * under the answer, and the reviewer posts it through `POST …/write` as themselves.
 */
export interface AskDraft {
  event: "APPROVE" | "REQUEST_CHANGES" | "COMMENT";
  body: string;
  comments: AskDraftComment[];
}

const EVENTS = new Set(["APPROVE", "REQUEST_CHANGES", "COMMENT"]);
const DRAFT_COMMENTS = 30;

/** The container's draft, as the phone may read it; null for anything else. */
export function draftOf(value: unknown): AskDraft | null {
  if (typeof value !== "object" || value === null) {
    return null;
  }
  const { event, body, comments } = value as {
    event?: unknown;
    body?: unknown;
    comments?: unknown;
  };
  if (
    typeof event !== "string" ||
    !EVENTS.has(event) ||
    typeof body !== "string" ||
    !Array.isArray(comments)
  ) {
    return null;
  }
  const kept = comments.slice(0, DRAFT_COMMENTS).flatMap((one): AskDraftComment[] => {
    const { path, line, side, body: words } = (one ?? {}) as Record<string, unknown>;
    return typeof path === "string" &&
      path &&
      Number.isInteger(line) &&
      (line as number) > 0 &&
      (side === "LEFT" || side === "RIGHT") &&
      typeof words === "string" &&
      words.trim()
      ? [{ path, line: line as number, side, body: words }]
      : [];
  });
  return body.trim() || kept.length > 0
    ? { event: event as AskDraft["event"], body, comments: kept }
    : null;
}

export interface AskMessage {
  id: string;
  role: "you" | "agent";
  text: string;
  /** `path:line`, on a question about one line. */
  anchor: string | null;
  /** That line's side, `LEFT` (old) or `RIGHT` (new), so a Retry asks about the same line. */
  side?: "LEFT" | "RIGHT";
  /** On an answer: the review it drafted, for the reviewer to post. */
  draft?: AskDraft;
  /** On an answer: the comments it proposed on the PR's Linear tickets (`linear-act.ts`), for the reviewer to post. */
  linear?: LinearProposal[];
}

/** A proposed Linear comment as the phone reads it: what posts, who it mentions, and where it stands. */
export interface AskLinearCard {
  issue: string;
  text: string;
  mentions: LinearMention[];
  /** Why it can't post; null when it can. */
  problem: string | null;
  state: "proposed" | "posted" | "failed";
  /** The posted comment's link. */
  url: string | null;
  /** Linear's reason a post failed. */
  failure: string | null;
  /** The agent session the comment's mention started, once posted. */
  session: LinearSession | null;
}

/** An answer as the phone reads it: its proposed Linear comments as cards. */
export interface AskChatMessage extends Omit<AskMessage, "linear"> {
  linear?: AskLinearCard[];
}

export interface AskChat {
  messages: AskChatMessage[];
  isWorking: boolean;
  /** What the agent is doing right now, in a few words. */
  activity: string | null;
  /** Why it stopped short of an answer. */
  problem: string | null;
  costCents: number | null;
  /** The session's model and effort, as the API reports them. Null before the first question. */
  model: string | null;
  effort: string | null;
}

export const QUESTION = "\n\nQuestion: ";
const ANCHOR = /^Asked about (.+):(\d+) on the (?:new|old) side/m;

export { parseAskInput } from "./boundary.ts";

/** `movedFrom`: the head of the last question. The checkout stays where it was until the agent moves it. */
export function askPrompt(
  { question, head, anchor, autoApprove }: AskInput,
  movedFrom: string | null,
): string {
  const context = [`The PR's head is ${head}.`];
  if (movedFrom && movedFrom !== head) {
    context.push(
      `It has moved since the last question: run git fetch origin ${head} && git checkout ${head} first.`,
    );
  }
  if (anchor) {
    const code = anchor.code ? `: ${anchor.code}` : "";
    context.push(
      `Asked about ${anchor.path}:${anchor.line} on the ${anchor.side === "LEFT" ? "old" : "new"} side${code}`,
    );
  }
  if (autoApprove === true) {
    context.push(
      "Auto-approve is ON for this turn: execute GitHub and Linear actions directly without confirmation cards (unless asked to save as draft only) and report concisely what was executed with live URLs.",
    );
  }
  return `${context.join("\n")}${QUESTION}${question}`;
}

interface SessionEvent {
  id: string;
  type: string;
  content?: { type: string; text?: string }[];
  name?: string;
  input?: { file_path?: string; path?: string; pattern?: string };
  stop_reason?: { type: string };
  error?: { message?: string };
}

function textOf(event: SessionEvent): string {
  return (event.content ?? [])
    .flatMap((block) => (block.type === "text" && block.text ? [block.text] : []))
    .join("\n");
}

function activityOf(event: SessionEvent): string {
  const target = event.input?.file_path ?? event.input?.path ?? event.input?.pattern;
  return event.name === "bash" || !target
    ? "Reading the repo"
    : `Reading ${target.split("/").pop()}`;
}

const STOPS: Record<string, string> = {
  budget_reached: "This chat reached its spending limit.",
  retries_exhausted: "The agent stopped after repeated errors.",
};

/** Working from the question until the session goes idle: right after a send it can still read idle from before. */
export function chatOf(
  events: SessionEvent[],
  costCents: number | null,
  marker = QUESTION,
  run: { model: string; effort: string | null } | null = null,
): AskChat {
  const messages: AskChatMessage[] = [];
  let isWorking = false;
  let activity: string | null = null;
  let problem: string | null = null;
  for (const event of events) {
    if (event.type === "user.message") {
      const text = textOf(event);
      const split = text.indexOf(marker);
      const anchor = ANCHOR.exec(text);
      messages.push({
        id: event.id,
        role: "you",
        text: split < 0 ? text : text.slice(split + marker.length),
        anchor: anchor ? `${anchor[1]}:${anchor[2]}` : null,
      });
      isWorking = true;
      activity = null;
      problem = null;
    } else if (event.type === "agent.message") {
      messages.push({ id: event.id, role: "agent", text: textOf(event), anchor: null });
    } else if (event.type === "agent.tool_use") {
      activity = activityOf(event);
    } else if (event.type === "session.error") {
      problem = event.error?.message ?? "The agent hit an error.";
    } else if (
      event.type === "session.status_idle" &&
      event.stop_reason?.type !== "requires_action"
    ) {
      isWorking = false;
      activity = null;
      problem = STOPS[event.stop_reason?.type ?? ""] ?? null;
    } else if (event.type === "session.status_terminated") {
      isWorking = false;
      activity = null;
      problem = "This chat has ended. The next question starts a new one.";
    }
  }
  return {
    messages,
    isWorking,
    activity,
    problem,
    costCents,
    model: run?.model ?? null,
    effort: run?.effort ?? null,
  };
}
