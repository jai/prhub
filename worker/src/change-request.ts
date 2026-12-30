/**
 * Detection, deduplication, evidence framing, and structured verdict normalization for re-requested PRs where the
 * viewer previously requested changes (`worker/prompts/change-request-check.md`).
 */
import { z } from "zod";
import type { Sha } from "./ids.ts";
import { isGenerated } from "./key-lines.ts";

export const CHANGE_REQUEST_VERDICTS = [
  "addressed",
  "partly_fixed",
  "not_addressed",
  "unclear",
] as const;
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
  /** Absent on legacy rows. Null if the full result was unavailable when the row was refreshed. */
  pointCount?: number | null;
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
  pointCount: z.number().int().nonnegative().nullish(),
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
/** Bump when verification logic/prompt changes materially so previously cached verdicts re-run cleanly on refresh. */
const CHANGE_REQUEST_FINGERPRINT_VERSION = "v2";

/** Case-insensitive GitHub login comparison. */
export function sameLogin(a: string | null | undefined, b: string | null | undefined): boolean {
  return Boolean(a && b && a.toLowerCase() === b.toLowerCase());
}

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
    CHANGE_REQUEST_FINGERPRINT_VERSION,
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
    (review) => sameLogin(review.author?.login, login) && review.state !== "PENDING",
  );
  const standing = own.findLast((review) => DECISIONS.includes(review.state));
  if (standing?.state !== "CHANGES_REQUESTED") {
    return null;
  }
  const requestedAt = standing.submittedAt ?? null;
  const isCurrentlyRequested = node.reviewRequests.nodes.some((request) =>
    sameLogin(request.requestedReviewer?.login, login),
  );
  const reRequestedEventAt =
    node.requestEvents.nodes
      .filter(
        (event) =>
          sameLogin(event.requestedReviewer?.login, login) &&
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
  result: Pick<ChangeRequestCheckResult, "verdict" | "summary" | "checkedAt" | "items">,
): ChangeRequestCheckSummary {
  return {
    status: "ready",
    verdict: result.verdict,
    pointCount: result.items.length,
    summary: result.summary,
    checkedAt: result.checkedAt,
  };
}

function verdictOf(items: ChangeRequestCheckItem[]): ChangeRequestVerdict {
  if (items.every((item) => item.status === "unclear")) return "unclear";
  const fixed = items.filter((item) => item.status === "fixed").length;
  if (fixed === items.length) return "addressed";
  return fixed === 0 ? "not_addressed" : "partly_fixed";
}

// Older checks stored the model's verdict. Keep the evidence, metadata and check identity intact.
const CachedChangeRequestCheckSchema = ChangeRequestCheckAnswerSchema.loose().extend({
  checkedAt: z.string(),
});

export function readCachedChangeRequestCheck(body: string) {
  const cached = CachedChangeRequestCheckSchema.parse(JSON.parse(body));
  const verdict = verdictOf(cached.items);
  return { ...cached, verdict, summary: summaryFor(cached.summary, verdict) };
}

const DEFAULT_SUMMARIES: Record<ChangeRequestVerdict, string> = {
  addressed: "All requested changes were addressed.",
  partly_fixed: "Some requested changes were addressed.",
  not_addressed: "One or more requested changes remain unaddressed.",
  unclear: "Could not determine whether the requested changes were addressed.",
};

export function summaryFor(summary: string, verdict: ChangeRequestVerdict): string {
  const text = summary.trim();
  return !text || Object.values(DEFAULT_SUMMARIES).includes(text)
    ? DEFAULT_SUMMARIES[verdict]
    : text;
}

/** Cleans and bounds model output into a reliable structured verdict and per-point breakdown. */
export function normalizeChangeRequestAnswer(
  answer: ChangeRequestCheckAnswer,
): Pick<ChangeRequestCheckResult, "verdict" | "summary" | "items"> {
  const points = answer.items
    .map((item) => ({
      point: item.point.trim(),
      status: item.status,
      note: item.note.trim(),
    }))
    .filter((item) => item.point.length > 0);
  const items = points.slice(0, 8);
  // Preserve the verdict at the cap, including an open point after eight uncertain ones.
  if (points.length > items.length && verdictOf(points) !== verdictOf(items)) {
    const fixed = points.find((point) => point.status === "fixed");
    const unresolved = points.find(
      (point) => point.status === "open" || point.status === "replied",
    );
    const different =
      items[0].status === "fixed"
        ? points.find((point) => point.status !== "fixed")
        : (fixed ?? unresolved);
    if (different) items[items.length - 1] = different;
  }
  const verdict = verdictOf(items);
  return { verdict, summary: summaryFor(answer.summary, verdict), items };
}

// --- Diff filtering, file prioritization, and REST thread reply merging ---------------------------------------------

export interface DiffSection {
  path: string;
  raw: string;
}

function diffSectionPath(section: string): string | null {
  const clean = section.replace(/\r\n/g, "\n");
  const fromHeader =
    /^\+\+\+ b\/(.+)$/m.exec(clean)?.[1] ??
    /^rename to (.+)$/m.exec(clean)?.[1] ??
    /^--- a\/(.+)$/m.exec(clean)?.[1] ??
    /^a\/.+? b\/(.+)$/m.exec(clean)?.[1];
  return fromHeader ? fromHeader.trim() : null;
}

/** Splits a unified git diff into per-file sections with their target path. */
export function splitDiffSections(diff: string): DiffSection[] {
  if (!diff.trim()) {
    return [];
  }
  return diff
    .split(/^diff --git /m)
    .slice(1)
    .flatMap((section) => {
      const path = diffSectionPath(section);
      return path ? [{ path, raw: `diff --git ${section}`.trimEnd() }] : [];
    });
}

const GENERIC_STEMS = new Set(["index", "main", "mod", "init", "types", "utils", "helpers", "app"]);

/** Normalizes a file path to its test-stripped lowercase basename stem for matching code <-> test companions. */
function companionStem(path: string): string | null {
  const base = (path.split("/").pop() ?? "").toLowerCase();
  const withoutExt = base.replace(/\.[^.]+$/, "");
  const stripped = withoutExt.replace(/(?:\.(?:test|spec)|_(?:test|spec)|tests?|spec)$/i, "");
  if (stripped.length < 3 || GENERIC_STEMS.has(stripped)) {
    return null;
  }
  return stripped;
}

function textMentionsPath(lowerTexts: readonly string[], path: string): boolean {
  const lowerPath = path.toLowerCase();
  const base = lowerPath.split("/").pop() ?? lowerPath;
  const stem = companionStem(path);
  return lowerTexts.some((text) => {
    if (text.includes(lowerPath) || (base.length >= 4 && text.includes(base))) {
      return true;
    }
    if (stem && stem.length >= 5) {
      const escaped = stem.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
      return new RegExp(`(?<![a-z0-9])${escaped}(?![a-z0-9])`).test(text);
    }
    return false;
  });
}

/**
 * Orders relevant non-generated PR files so review-thread files, files referenced by name in review text, and their
 * companion implementation/test files always come first before remaining PR files.
 */
export function prioritizeChangeRequestPaths(params: {
  threadPaths: readonly string[];
  prPaths: readonly string[];
  reviewTexts: readonly string[];
}): string[] {
  const seen = new Set<string>();
  const ordered: string[] = [];
  const add = (path: string) => {
    if (!path || isGenerated(path) || seen.has(path)) {
      return;
    }
    seen.add(path);
    ordered.push(path);
  };

  for (const path of params.threadPaths) {
    add(path);
  }

  const lowerTexts = params.reviewTexts.map((text) => text.toLowerCase()).filter(Boolean);
  for (const path of params.prPaths) {
    if (!isGenerated(path) && !seen.has(path) && textMentionsPath(lowerTexts, path)) {
      add(path);
    }
  }

  const anchorStems = new Set(
    ordered.map(companionStem).filter((stem): stem is string => stem !== null),
  );
  if (anchorStems.size > 0) {
    for (const path of params.prPaths) {
      const stem = companionStem(path);
      if (stem && anchorStems.has(stem)) {
        add(path);
      }
    }
  }

  for (const path of params.prPaths) {
    add(path);
  }
  return ordered;
}

export interface PreparedDiff {
  text: string;
  includedPaths: string[];
  omittedPaths: string[];
  strippedUnrelatedCount: number;
}

/**
 * Strips generated files and (when `allowedPaths` is provided) unrelated rebase/merge-from-main files from a unified
 * diff, reorders sections with `priorityPaths` first, and optionally caps total length while keeping priority files.
 */
export function prepareDiffForCheck(
  diff: string,
  options: {
    allowedPaths?: ReadonlySet<string> | null;
    priorityPaths: readonly string[];
    maxChars?: number;
  },
): PreparedDiff {
  const sections = splitDiffSections(diff);
  if (sections.length === 0) {
    const trimmed = diff.trim();
    const capped =
      options.maxChars !== undefined && trimmed.length > options.maxChars
        ? `${trimmed.slice(0, options.maxChars)}\n[truncated]`
        : trimmed;
    return { text: capped, includedPaths: [], omittedPaths: [], strippedUnrelatedCount: 0 };
  }
  const allowed =
    options.allowedPaths && options.allowedPaths.size > 0 ? options.allowedPaths : null;
  let strippedUnrelatedCount = 0;
  const kept: { section: DiffSection; originalIndex: number }[] = [];
  sections.forEach((section, index) => {
    if (isGenerated(section.path)) {
      return;
    }
    if (allowed && !allowed.has(section.path)) {
      strippedUnrelatedCount += 1;
      return;
    }
    kept.push({ section, originalIndex: index });
  });

  const rank = new Map(options.priorityPaths.map((path, index) => [path, index]));
  kept.sort((a, b) => {
    const ra = rank.get(a.section.path);
    const rb = rank.get(b.section.path);
    if (ra !== undefined && rb !== undefined) {
      return ra - rb;
    }
    if (ra !== undefined) {
      return -1;
    }
    if (rb !== undefined) {
      return 1;
    }
    return a.originalIndex - b.originalIndex;
  });

  const includedChunks: string[] = [];
  const includedPaths: string[] = [];
  const omittedPaths: string[] = [];
  let used = 0;
  for (const { section } of kept) {
    if (options.maxChars === undefined) {
      includedChunks.push(section.raw);
      includedPaths.push(section.path);
      continue;
    }
    const separator = includedChunks.length > 0 ? 2 : 0;
    const remaining = options.maxChars - used - separator;
    if (section.raw.length <= remaining) {
      includedChunks.push(section.raw);
      includedPaths.push(section.path);
      used += section.raw.length + separator;
    } else if (includedChunks.length === 0 && remaining > 200) {
      includedChunks.push(`${section.raw.slice(0, remaining)}\n[truncated]`);
      includedPaths.push(section.path);
      used = options.maxChars;
    } else {
      omittedPaths.push(section.path);
    }
  }
  return {
    text: includedChunks.join("\n\n"),
    includedPaths,
    omittedPaths,
    strippedUnrelatedCount,
  };
}

export interface RestPullReviewComment {
  id: number;
  in_reply_to_id?: number | null;
  path: string;
  line?: number | null;
  original_line?: number | null;
  side?: string | null;
  body: string;
  created_at: string;
  diff_hunk?: string | null;
  user?: { login?: string | null } | null;
  pull_request_review_id?: number | null;
}

function commentSignature(author: string, createdAt: string, body: string): string {
  return `${author.toLowerCase()}\u001f${createdAt}\u001f${body.trim()}`;
}

/**
 * Reconstructs review threads from REST `GET /repos/:owner/:repo/pulls/:n/comments` (`in_reply_to_id`) and merges any
 * replies or reviewer threads that GraphQL pagination truncated.
 */
export function mergeRestReviewCommentsIntoThreads(
  threads: readonly EvidenceThread[],
  restComments: readonly RestPullReviewComment[],
  reviewer: string,
): EvidenceThread[] {
  if (restComments.length === 0) {
    return [...threads];
  }
  const byRoot = new Map<number, RestPullReviewComment[]>();
  for (const comment of restComments) {
    const rootId = comment.in_reply_to_id ?? comment.id;
    const group = byRoot.get(rootId) ?? [];
    group.push(comment);
    byRoot.set(rootId, group);
  }
  const merged: EvidenceThread[] = threads.map((thread) => ({
    ...thread,
    comments: [...thread.comments],
  }));

  for (const group of byRoot.values()) {
    group.sort((a, b) => a.created_at.localeCompare(b.created_at));
    const root = group[0]!;
    const rootAuthor = root.user?.login ?? "ghost";
    const rootSig = commentSignature(rootAuthor, root.created_at, root.body);
    const existing = merged.find(
      (thread) =>
        thread.path === root.path &&
        thread.comments.some(
          (comment) =>
            commentSignature(comment.author, comment.createdAt, comment.body) === rootSig,
        ),
    );
    if (existing) {
      const existingSigs = new Set(
        existing.comments.map((comment) =>
          commentSignature(comment.author, comment.createdAt, comment.body),
        ),
      );
      for (const comment of group) {
        const author = comment.user?.login ?? "ghost";
        const sig = commentSignature(author, comment.created_at, comment.body);
        if (!existingSigs.has(sig)) {
          existingSigs.add(sig);
          existing.comments.push({
            author,
            body: comment.body,
            createdAt: comment.created_at,
            diffHunk: comment.diff_hunk ?? null,
            reviewId: comment.pull_request_review_id
              ? String(comment.pull_request_review_id)
              : null,
            reviewState: null,
          });
        }
      }
      existing.comments.sort((a, b) => a.createdAt.localeCompare(b.createdAt));
      continue;
    }
    if (!group.some((comment) => sameLogin(comment.user?.login, reviewer))) {
      continue;
    }
    merged.push({
      path: root.path,
      line: root.line ?? null,
      originalLine: root.original_line ?? null,
      diffSide: root.side ?? "RIGHT",
      isResolved: false,
      isOutdated: root.line === null || root.line === undefined,
      comments: group.map((comment) => ({
        author: comment.user?.login ?? "ghost",
        body: comment.body,
        createdAt: comment.created_at,
        diffHunk: comment.diff_hunk ?? null,
        reviewId: comment.pull_request_review_id ? String(comment.pull_request_review_id) : null,
        reviewState: null,
      })),
    });
  }
  return merged;
}

// --- Prompt evidence builder with strict XML boundary escaping ------------------------------------------------------

const FENCE_TAGS = [
  "pr-metadata",
  "change-request",
  "review-threads",
  "other-review-threads",
  "comments-since-review",
  "commits-since-review",
  "changed-files",
  "diff-since-review",
  "current-files",
] as const;

const MAX_BODY_CHARS = 4_000;
const MAX_COMMENT_CHARS = 2_000;
const MAX_HUNK_CHARS = 1_200;
const MAX_DIFF_CHARS = 90_000;
const MAX_AGENT_DIFF_CHARS = 40_000;
const MAX_FILES_TOTAL_CHARS = 80_000;
const MAX_FILE_CHARS = 16_000;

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

export interface EvidenceChangedFile {
  path: string;
  additions: number;
  deletions: number;
  changeType?: string | null;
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
  otherThreads?: EvidenceThread[];
  commentsSinceReview: EvidenceComment[];
  commitsSinceReview: EvidenceCommit[];
  changedFiles?: EvidenceChangedFile[];
  diffSource: "compare" | "unchanged_head" | "full_pr_diff_fallback" | "unavailable";
  diffText: string;
  omittedDiffPaths?: string[];
  currentFiles: ReadonlyMap<string, string>;
  /** True when running inside the tool-equipped `/check` agent with a full repo checkout at `HEAD`. */
  toolMode?: boolean;
  /** True when `.prhub-compare.diff` is placed in the checkout beside `.prhub-pr.diff`. */
  hasCompareDiff?: boolean;
  hasMoreComments?: boolean;
  hasMoreReviewThreads?: boolean;
}

function formatThreads(threads: readonly EvidenceThread[]): string {
  return threads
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
    .join("\n\n");
}

/** Formats all untrusted PR evidence inside strictly fenced XML blocks for `change-request-check.md`. */
export function buildChangeRequestPromptInput(evidence: ChangeRequestEvidence): string {
  const toolNotes: string[] = [];
  if (evidence.toolMode) {
    toolNotes.push(
      `Checkout: repository checked out at HEAD (${evidence.head}). Full PR diff is in .prhub-pr.diff${
        evidence.hasCompareDiff
          ? "; incremental diff since the change request is in .prhub-compare.diff"
          : ""
      }. Open and inspect relevant source and test files at HEAD directly with Read/Grep/Glob/git before deciding.`,
    );
    if (evidence.hasMoreReviewThreads || evidence.hasMoreComments) {
      toolNotes.push(
        `Additional GitHub discussion may exist beyond the initial snapshot; use github_api (GET /repos/${evidence.repo}/pulls/${evidence.number}/comments or /issues/${evidence.number}/comments) if needed.`,
      );
    }
  }
  const metadata = [
    `PR: ${evidence.repo}#${evidence.number}`,
    `Title: ${clip(evidence.title, 300)}`,
    `Author: ${clip(evidence.author, 100)}`,
    `Reviewer: ${clip(evidence.reviewer, 100)}`,
    `Branch: ${clip(evidence.headBranch, 200)} -> ${clip(evidence.base, 200)}`,
    `HEAD: ${evidence.head}`,
    `Change request submitted: ${evidence.requestedChangesAt ?? "unknown"}`,
    `Re-requested: ${evidence.reRequestedAt ?? "yes (timestamp unavailable)"}`,
    ...toolNotes,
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
    evidence.threads.length > 0 ? formatThreads(evidence.threads) : "(no reviewer inline threads)";

  const otherThreadsBlock =
    evidence.otherThreads && evidence.otherThreads.length > 0
      ? formatThreads(evidence.otherThreads)
      : null;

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

  const changedFilesBlock =
    evidence.changedFiles && evidence.changedFiles.length > 0
      ? evidence.changedFiles
          .map(
            (file) =>
              `- ${clip(file.path, 260)} (+${file.additions}/-${file.deletions}${
                file.changeType ? `, ${file.changeType}` : ""
              })`,
          )
          .join("\n")
      : null;

  const diffHeader = {
    compare: "Incremental diff from change-request commit to HEAD:",
    unchanged_head: "HEAD is unchanged since the change request (no code changes pushed).",
    full_pr_diff_fallback:
      "Compare diff unavailable or diverged (branch may have been rebased/force-pushed); showing prioritized PR diff at HEAD:",
    unavailable: "Diff unavailable from GitHub.",
  }[evidence.diffSource];

  const diffLimit = evidence.toolMode ? MAX_AGENT_DIFF_CHARS : MAX_DIFF_CHARS;
  const omittedNote =
    evidence.omittedDiffPaths && evidence.omittedDiffPaths.length > 0
      ? `\n[Additional files omitted from inline excerpt: ${evidence.omittedDiffPaths
          .slice(0, 30)
          .map((path) => clip(path, 200))
          .join(", ")}${
          evidence.toolMode
            ? ". Read them directly from the checkout at HEAD or .prhub-pr.diff."
            : ""
        }]`
      : "";
  const diffBlock = evidence.diffText.trim()
    ? `${diffHeader}\n${clip(evidence.diffText, diffLimit)}${omittedNote}`
    : `${diffHeader}${omittedNote}`;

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
    fileSections.length > 0
      ? fileSections.join("\n\n")
      : evidence.toolMode
        ? "(read any file directly from the repository checkout at HEAD with Read/Grep/Glob)"
        : "(no current file snapshots included)";

  return [
    `<pr-metadata>\n${metadata}\n</pr-metadata>`,
    `<change-request>\n${reviewsBlock}\n</change-request>`,
    `<review-threads>\n${threadsBlock}\n</review-threads>`,
    ...(otherThreadsBlock
      ? [`<other-review-threads>\n${otherThreadsBlock}\n</other-review-threads>`]
      : []),
    `<comments-since-review>\n${commentsBlock}\n</comments-since-review>`,
    `<commits-since-review>\n${commitsBlock}\n</commits-since-review>`,
    ...(changedFilesBlock ? [`<changed-files>\n${changedFilesBlock}\n</changed-files>`] : []),
    `<diff-since-review>\n${diffBlock}\n</diff-since-review>`,
    `<current-files>\n${filesBlock}\n</current-files>`,
  ].join("\n\n");
}
