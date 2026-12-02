/**
 * Detection, deduplication, evidence framing, and structured verdict normalization for re-requested PRs where the
 * viewer previously requested changes (`worker/prompts/change-request-check.md`).
 */
import { z } from "zod";
import type { Sha } from "./ids.ts";

export const CHANGE_REQUEST_VERDICTS = ["addressed", "not_addressed", "unclear"] as const;
export type ChangeRequestVerdict = (typeof CHANGE_REQUEST_VERDICTS)[number];

export const CHANGE_REQUEST_ITEM_STATUSES = ["fixed", "replied", "open", "unclear"] as const;
export type ChangeRequestItemStatus = (typeof CHANGE_REQUEST_ITEM_STATUSES)[number];

export interface ChangeRequestCheckItem {
  point: string;
  status: ChangeRequestItemStatus;
  note: string;
}

/** Compact lifecycle and verdict carried on `RowStatus.changeRequest` for instant PR list rendering. */
export interface ChangeRequestCheckSummary {
  status: "checking" | "ready" | "failed";
  verdict?: ChangeRequestVerdict;
  summary?: string;
  checkedAt?: string;
  error?: string;
}

/** Stored on `RowStatus.changeRequest` when the viewer has a standing `CHANGES_REQUESTED` review on an open PR. */
export interface ChangeRequestInfo {
  requestedAt: string | null;
  reRequested: boolean;
  reRequestedAt: string | null;
  /** Deterministic dedup key for `(head, requestedAt, reRequestedAt, latestDiscussionAt)` when `reRequested` is true. */
  checkKey?: string | null;
  /** Background AI check state for `checkKey`. Absent when not re-requested or when AI is unconfigured. */
  check?: ChangeRequestCheckSummary | null;
}

/** Full structured AI check payload stored in R2 and returned by `GET /prs/:owner/:repo/:n/change-request-check`. */
export interface ChangeRequestCheckResult {
  verdict: ChangeRequestVerdict;
  summary: string;
  items: ChangeRequestCheckItem[];
  checkedAt: string;
  head: Sha;
  checkKey: string;
  requestedChangesAt: string | null;
  reRequestedAt: string | null;
  tokens: { input: number; output: number };
  model: string;
  effort: "low" | "medium" | "high";
  costCents: number | null;
}

export const ChangeRequestCheckAnswerSchema = z.object({
  verdict: z.enum(CHANGE_REQUEST_VERDICTS),
  summary: z.string(),
  items: z.array(
    z.object({
      point: z.string(),
      status: z.enum(CHANGE_REQUEST_ITEM_STATUSES),
      note: z.string(),
    }),
  ),
});

export type ChangeRequestCheckAnswer = z.infer<typeof ChangeRequestCheckAnswerSchema>;

export const ChangeRequestCheckSummarySchema = z.object({
  status: z.enum(["checking", "ready", "failed"]),
  verdict: z.enum(CHANGE_REQUEST_VERDICTS).optional(),
  summary: z.string().optional(),
  checkedAt: z.string().optional(),
  error: z.string().optional(),
});

export const ChangeRequestInfoSchema = z.object({
  requestedAt: z.string().nullable(),
  reRequested: z.boolean(),
  reRequestedAt: z.string().nullable(),
  checkKey: z.string().nullable().optional(),
  check: ChangeRequestCheckSummarySchema.nullable().optional(),
});

const CHECK_KEY_PATTERN = /^[a-f0-9]{16}$/;

/** Validates a 16-hex-char deterministic change-request dedup key. */
export function isChangeRequestCheckKey(value: unknown): value is string {
  return typeof value === "string" && CHECK_KEY_PATTERN.test(value);
}

/**
 * Synchronous deterministic 64-bit hex fingerprint (dual independent FNV-1a 32-bit lanes) so `pullRequest()` stays pure
 * and synchronous across Cloudflare Workers and Node tests without extra runtime dependencies.
 */
export function changeRequestFingerprint(parts: {
  head: string;
  requestedAt: string | null;
  reRequestedAt: string | null;
  latestDiscussionAt: string | null;
}): string {
  const payload = [
    parts.head,
    parts.requestedAt ?? "",
    parts.reRequestedAt ?? "",
    parts.latestDiscussionAt ?? "",
  ].join("\u001f");
  const bytes = new TextEncoder().encode(payload);
  let low = 0x811c9dc5;
  let high = 0x01000193;
  for (let i = 0; i < bytes.length; i += 1) {
    const byte = bytes[i]!;
    low ^= byte;
    low = Math.imul(low, 0x01000193) >>> 0;
    high ^= (byte + i * 31) & 0xff;
    high = Math.imul(high, 0x85ebca6b) >>> 0;
  }
  return `${high.toString(16).padStart(8, "0")}${low.toString(16).padStart(8, "0")}`;
}

const DECISIONS = ["APPROVED", "CHANGES_REQUESTED", "DISMISSED"];

interface TimestampedComment {
  author: { login: string } | null;
  createdAt: string;
  state?: string;
}

interface ReviewLike {
  author: { login: string } | null;
  state: string;
  submittedAt: string | null;
}

interface RequestEventLike {
  createdAt?: string;
  requestedReviewer?: { login?: string } | null;
}

export interface ChangeRequestDetectionNode {
  state: string;
  author: { login: string } | null;
  reviewRequests: {
    nodes: { requestedReviewer: { login?: string } | null }[];
  };
  requestEvents: { nodes: RequestEventLike[] };
  reviews: { nodes: ReviewLike[] };
  comments: { nodes: TimestampedComment[] };
  reviewThreads: { nodes: { comments: { nodes: TimestampedComment[] } }[] };
}

function isAfter(candidate: string | null | undefined, baseline: string | null): boolean {
  if (!candidate) {
    return false;
  }
  if (!baseline) {
    return true;
  }
  const c = Date.parse(candidate);
  const b = Date.parse(baseline);
  if (Number.isFinite(c) && Number.isFinite(b)) {
    return c > b;
  }
  return candidate > baseline;
}

/**
 * Ignores third-party CI/status `[bot]` noise so routine status bot comments do not re-trigger AI checks, while keeping
 * comments from human collaborators and from the PR's own author (including bot PR authors).
 */
function isRelevantDiscussionAuthor(
  commentLogin: string | null | undefined,
  prAuthorLogin: string | null | undefined,
): boolean {
  if (!commentLogin) {
    return false;
  }
  if (prAuthorLogin && commentLogin.toLowerCase() === prAuthorLogin.toLowerCase()) {
    return true;
  }
  return !commentLogin.toLowerCase().endsWith("[bot]");
}

/**
 * Latest relevant comment, thread reply, or submitted review posted after `requestedAt`. Used in the dedup key so
 * comment-only author pushback ("won't fix") triggers a fresh check even when HEAD has not moved.
 */
export function latestReviewDiscussionAt(
  node: Pick<ChangeRequestDetectionNode, "author" | "comments" | "reviewThreads" | "reviews">,
  requestedAt: string | null,
): string | null {
  const prAuthor = node.author?.login ?? null;
  const times: string[] = [];
  for (const comment of node.comments.nodes) {
    if (
      comment.state !== "PENDING" &&
      isRelevantDiscussionAuthor(comment.author?.login, prAuthor) &&
      isAfter(comment.createdAt, requestedAt)
    ) {
      times.push(comment.createdAt);
    }
  }
  for (const thread of node.reviewThreads.nodes) {
    for (const comment of thread.comments.nodes) {
      if (
        comment.state !== "PENDING" &&
        isRelevantDiscussionAuthor(comment.author?.login, prAuthor) &&
        isAfter(comment.createdAt, requestedAt)
      ) {
        times.push(comment.createdAt);
      }
    }
  }
  for (const review of node.reviews.nodes) {
    if (
      review.state !== "PENDING" &&
      review.submittedAt &&
      isRelevantDiscussionAuthor(review.author?.login, prAuthor) &&
      isAfter(review.submittedAt, requestedAt)
    ) {
      times.push(review.submittedAt);
    }
  }
  return times.sort().at(-1) ?? null;
}

/**
 * Detects whether `login` has a standing `CHANGES_REQUESTED` review on an open PR, and whether their review was
 * re-requested afterward. Returns null when the viewer is not blocking the PR with a change request.
 */
export function changeRequestInfoOf(
  node: ChangeRequestDetectionNode,
  login: string,
  head: string,
): ChangeRequestInfo | null {
  if (node.state !== "OPEN") {
    return null;
  }
  const own = node.reviews.nodes.filter(
    (review) => review.author?.login === login && review.state !== "PENDING",
  );
  const standing = own.findLast((review) => DECISIONS.includes(review.state));
  if (standing?.state !== "CHANGES_REQUESTED") {
    return null;
  }
  const requestedAt = standing.submittedAt ?? null;
  const isCurrentlyRequested = node.reviewRequests.nodes.some(
    (request) => request.requestedReviewer?.login === login,
  );
  const reRequestedEventAt =
    node.requestEvents.nodes
      .filter(
        (event) =>
          event.requestedReviewer?.login === login &&
          Boolean(event.createdAt) &&
          isAfter(event.createdAt, requestedAt),
      )
      .map((event) => event.createdAt as string)
      .sort()
      .at(-1) ?? null;
  const reRequested = isCurrentlyRequested;
  const reRequestedAt = reRequested ? reRequestedEventAt : null;
  if (!reRequested) {
    return { requestedAt, reRequested: false, reRequestedAt: null };
  }
  const checkKey = changeRequestFingerprint({
    head,
    requestedAt,
    reRequestedAt,
    latestDiscussionAt: latestReviewDiscussionAt(node, requestedAt),
  });
  return { requestedAt, reRequested: true, reRequestedAt, checkKey };
}

/**
 * Attaches stored `PrIndex` check state onto a row's `changeRequest` only when the PR is still re-requested and the
 * stored key matches the row's current `checkKey`, preventing stale verdicts after new commits or replies.
 */
export function attachStoredChangeRequestCheck(
  info: ChangeRequestInfo | undefined,
  storedKey: string | null,
  storedState: string | null,
): ChangeRequestInfo | undefined {
  if (!info) {
    return undefined;
  }
  if (!info.reRequested || !info.checkKey || storedKey !== info.checkKey || !storedState) {
    return info;
  }
  try {
    const parsed = ChangeRequestCheckSummarySchema.safeParse(JSON.parse(storedState));
    return parsed.success ? { ...info, check: parsed.data } : info;
  } catch {
    return info;
  }
}

export function parseStoredChangeRequestCheck(
  storedState: string | null,
): ChangeRequestCheckSummary | null {
  if (!storedState) {
    return null;
  }
  try {
    const parsed = ChangeRequestCheckSummarySchema.safeParse(JSON.parse(storedState));
    return parsed.success ? parsed.data : null;
  } catch {
    return null;
  }
}

export function summaryOfCheckResult(
  result: Pick<ChangeRequestCheckResult, "verdict" | "summary" | "checkedAt">,
): ChangeRequestCheckSummary {
  return {
    status: "ready",
    verdict: result.verdict,
    summary: result.summary,
    checkedAt: result.checkedAt,
  };
}

const DEFAULT_SUMMARIES: Record<ChangeRequestVerdict, string> = {
  addressed: "All requested changes were addressed.",
  not_addressed: "One or more requested changes remain unaddressed.",
  unclear: "Could not determine whether the requested changes were addressed.",
};

/** Cleans and bounds model output into a reliable structured verdict and per-point breakdown. */
export function normalizeChangeRequestAnswer(
  answer: ChangeRequestCheckAnswer,
): Pick<ChangeRequestCheckResult, "verdict" | "summary" | "items"> {
  const items: ChangeRequestCheckItem[] = answer.items
    .map((item) => ({
      point: item.point.trim(),
      status: item.status,
      note: item.note.trim(),
    }))
    .filter((item) => item.point.length > 0)
    .slice(0, 8);
  const summary = answer.summary.trim() || DEFAULT_SUMMARIES[answer.verdict];
  return {
    verdict: answer.verdict,
    summary,
    items,
  };
}

// --- Prompt evidence builder with strict XML boundary escaping ------------------------------------------------------

const FENCE_TAGS = [
  "pr-metadata",
  "change-request",
  "review-threads",
  "comments-since-review",
  "commits-since-review",
  "diff-since-review",
  "current-files",
] as const;

const MAX_BODY_CHARS = 4_000;
const MAX_COMMENT_CHARS = 2_000;
const MAX_HUNK_CHARS = 1_200;
const MAX_DIFF_CHARS = 90_000;
const MAX_FILES_TOTAL_CHARS = 40_000;
const MAX_FILE_CHARS = 8_000;

/** Neutralizes any structural XML closing tag inside untrusted PR data so prompt injection cannot break fences. */
export function sanitizePromptData(text: string): string {
  let clean = text;
  for (const tag of FENCE_TAGS) {
    clean = clean.replace(new RegExp(`</${tag}\\b`, "gi"), `<\\/${tag}`);
  }
  return clean;
}

function clip(text: string, limit: number): string {
  const clean = sanitizePromptData(text.trim());
  return clean.length <= limit ? clean : `${clean.slice(0, limit)}\n[truncated]`;
}

export interface EvidenceReview {
  id: string;
  body: string;
  submittedAt: string | null;
  commitOid: string | null;
}

export interface EvidenceThreadComment {
  author: string;
  body: string;
  createdAt: string;
  diffHunk: string | null;
  reviewId: string | null;
  reviewState: string | null;
}

export interface EvidenceThread {
  path: string;
  line: number | null;
  originalLine: number | null;
  diffSide: string;
  isResolved: boolean;
  isOutdated: boolean;
  comments: EvidenceThreadComment[];
}

export interface EvidenceComment {
  author: string;
  body: string;
  createdAt: string;
}

export interface EvidenceCommit {
  oid: string;
  committedDate: string;
  messageHeadline: string;
  author: string;
}

export interface ChangeRequestEvidence {
  repo: string;
  number: number;
  title: string;
  body: string;
  author: string;
  reviewer: string;
  head: string;
  base: string;
  headBranch: string;
  requestedChangesAt: string | null;
  reRequestedAt: string | null;
  changeRequestReviews: EvidenceReview[];
  threads: EvidenceThread[];
  commentsSinceReview: EvidenceComment[];
  commitsSinceReview: EvidenceCommit[];
  diffSource: "compare" | "unchanged_head" | "full_pr_diff_fallback" | "unavailable";
  diffText: string;
  currentFiles: ReadonlyMap<string, string>;
}

/** Formats all untrusted PR evidence inside strictly fenced XML blocks for `change-request-check.md`. */
export function buildChangeRequestPromptInput(evidence: ChangeRequestEvidence): string {
  const metadata = [
    `PR: ${evidence.repo}#${evidence.number}`,
    `Title: ${clip(evidence.title, 300)}`,
    `Author: ${clip(evidence.author, 100)}`,
    `Reviewer: ${clip(evidence.reviewer, 100)}`,
    `Branch: ${clip(evidence.headBranch, 200)} -> ${clip(evidence.base, 200)}`,
    `HEAD: ${evidence.head}`,
    `Change request submitted: ${evidence.requestedChangesAt ?? "unknown"}`,
    `Re-requested: ${evidence.reRequestedAt ?? "yes (timestamp unavailable)"}`,
    `Description:\n${evidence.body.trim() ? clip(evidence.body, MAX_BODY_CHARS) : "(none)"}`,
  ].join("\n");

  const reviewsBlock =
    evidence.changeRequestReviews.length > 0
      ? evidence.changeRequestReviews
          .map(
            (review, index) =>
              `Review #${index + 1} (submitted ${review.submittedAt ?? "unknown"}, commit ${review.commitOid ?? "unknown"}):\n${
                review.body.trim()
                  ? clip(review.body, MAX_COMMENT_CHARS)
                  : "(no top-level review body)"
              }`,
          )
          .join("\n\n")
      : "(no CHANGES_REQUESTED review body found)";

  const threadsBlock =
    evidence.threads.length > 0
      ? evidence.threads
          .map((thread, index) => {
            const lineLabel = thread.line ?? thread.originalLine ?? "file";
            const flags = [
              thread.isResolved ? "resolved" : "unresolved",
              thread.isOutdated ? "outdated" : "current",
            ].join(", ");
            const hunk = thread.comments[0]?.diffHunk
              ? `Diff hunk:\n${clip(thread.comments[0].diffHunk, MAX_HUNK_CHARS)}\n`
              : "";
            const replies = thread.comments
              .map(
                (comment) =>
                  `- @${clip(comment.author, 80)} (${comment.createdAt}${
                    comment.reviewState ? `, ${comment.reviewState}` : ""
                  }): ${clip(comment.body, MAX_COMMENT_CHARS)}`,
              )
              .join("\n");
            return `Thread #${index + 1}: ${clip(thread.path, 260)}:${lineLabel} (${thread.diffSide}, ${flags})\n${hunk}${replies}`;
          })
          .join("\n\n")
      : "(no reviewer inline threads)";

  const commentsBlock =
    evidence.commentsSinceReview.length > 0
      ? evidence.commentsSinceReview
          .map(
            (comment) =>
              `- @${clip(comment.author, 80)} (${comment.createdAt}): ${clip(comment.body, MAX_COMMENT_CHARS)}`,
          )
          .join("\n")
      : "(no PR comments since the change request)";

  const commitsBlock =
    evidence.commitsSinceReview.length > 0
      ? evidence.commitsSinceReview
          .map(
            (commit) =>
              `- ${commit.oid.slice(0, 10)} (${commit.committedDate}, ${clip(commit.author, 80)}): ${clip(commit.messageHeadline, 200)}`,
          )
          .join("\n")
      : evidence.diffSource === "unchanged_head"
        ? "(no commits pushed; HEAD is unchanged since the change request)"
        : "(no commits listed since the change request)";

  const diffHeader = {
    compare: "Incremental diff from change-request commit to HEAD:",
    unchanged_head: "HEAD is unchanged since the change request (no code changes pushed).",
    full_pr_diff_fallback:
      "Compare diff unavailable (branch may have been rebased/force-pushed); showing full PR diff at HEAD:",
    unavailable: "Diff unavailable from GitHub.",
  }[evidence.diffSource];

  const diffBlock = evidence.diffText.trim()
    ? `${diffHeader}\n${clip(evidence.diffText, MAX_DIFF_CHARS)}`
    : diffHeader;

  const fileSections: string[] = [];
  let usedChars = 0;
  for (const [path, source] of evidence.currentFiles) {
    if (usedChars >= MAX_FILES_TOTAL_CHARS) {
      break;
    }
    const budget = Math.min(MAX_FILE_CHARS, MAX_FILES_TOTAL_CHARS - usedChars);
    const body = clip(source, budget);
    fileSections.push(`--- ${clip(path, 260)} ---\n${body}`);
    usedChars += body.length;
  }
  const filesBlock =
    fileSections.length > 0 ? fileSections.join("\n\n") : "(no current file snapshots included)";

  return [
    `<pr-metadata>\n${metadata}\n</pr-metadata>`,
    `<change-request>\n${reviewsBlock}\n</change-request>`,
    `<review-threads>\n${threadsBlock}\n</review-threads>`,
    `<comments-since-review>\n${commentsBlock}\n</comments-since-review>`,
    `<commits-since-review>\n${commitsBlock}\n</commits-since-review>`,
    `<diff-since-review>\n${diffBlock}\n</diff-since-review>`,
    `<current-files>\n${filesBlock}\n</current-files>`,
  ].join("\n\n");
}
