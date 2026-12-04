/** What the phone can say on a PR, as Jai: the Worker's token is his. */
export type Write =
  | { kind: "comment"; body: string }
  | {
      kind: "review";
      event: "APPROVE" | "REQUEST_CHANGES" | "COMMENT";
      body: string;
      commit: string;
      comments: ReviewComment[];
    }
  | { kind: "resolve"; thread: string; resolved: boolean }
  | {
      kind: "line";
      body: string;
      commit: string;
      path: string;
      line: number;
      side: "LEFT" | "RIGHT";
    }
  | { kind: "reply"; body: string; thread: string }
  | { kind: "viewed"; pullRequest: string; path: string; viewed: boolean }
  | { kind: "update_branch"; commit: string }
  | { kind: "remove_request" }
  | { kind: "checkbox"; index: number; checked: boolean; task: string | null }
  | { kind: "edit_body"; body: string; base: string | null }
  | { kind: "merge"; method: "merge" | "squash" | "rebase"; commit: string }
  /** A label the repo already has, put on the PR; `name` in any case. */
  | { kind: "label_add"; name: string }
  /** A label taken off the PR; one that is not on it counts as done. */
  | { kind: "label_remove"; name: string }
  /** Requests review from a GitHub user (or team slug when `team` is true). */
  | { kind: "reviewer_add"; reviewer: string; team: boolean }
  /** Removes a pending review request for a GitHub user (or team slug when `team` is true). */
  | { kind: "reviewer_remove"; reviewer: string; team: boolean }
  | PendingWrite;

/**
 * What the phone does to the review the viewer has started on GitHub and not sent (the detail's `pendingReview`):
 * GitHub holds it, so the same review is there on github.com and on every device.
 */
export type PendingWrite =
  /** A comment that starts a thread: on a line, or with `file` on the whole file (`line` is then null). */
  | {
      kind: "pending_add";
      pullRequest: string;
      body: string;
      path: string;
      line: number | null;
      side: "LEFT" | "RIGHT";
      file: boolean;
    }
  /** A reply to a posted thread, held until the review is sent. */
  | { kind: "pending_reply"; thread: string; body: string }
  | { kind: "pending_edit"; comment: string; body: string }
  | { kind: "pending_delete"; comment: string }
  /** Sends the review; with none started, a review of these words alone. */
  | { kind: "pending_submit"; event: "APPROVE" | "REQUEST_CHANGES" | "COMMENT"; body: string }
  /** Deletes the review and its comments; none there counts as done. */
  | { kind: "pending_discard" };

const TASK = /^(\s*[-*] \[)[ xX](\] )/;

/**
 * The body with its task at `index` set, or null if it has no such task. Tasks are counted as the phone draws them, so
 * one inside an HTML comment or a code fence doesn't count.
 */
export function toggleTask(
  body: string,
  index: number,
  checked: boolean,
  task: string | null = null,
): string | null {
  const lines = body.split("\n");
  let seen = 0;
  let inFence = false;
  let inComment = false;
  for (const [number, line] of lines.entries()) {
    if (inComment) {
      inComment = !line.includes("-->");
    } else if (line.includes("<!--")) {
      inComment = !line.slice(line.indexOf("<!--")).includes("-->");
    } else if (/^\s*```/.test(line)) {
      inFence = !inFence;
    } else if (!inFence && TASK.test(line)) {
      if (seen === index) {
        // A late copy of a tap must not tick whatever task has since moved into this place.
        if (task !== null && line.replace(TASK, "").trim() !== task.trim()) {
          return null;
        }
        lines[number] = line.replace(TASK, `$1${checked ? "x" : " "}$2`);
        return lines.join("\n");
      }
      seen += 1;
    }
  }
  return null;
}

export interface ReviewComment {
  path: string;
  line: number;
  side: "LEFT" | "RIGHT";
  body: string;
}

export { parseWrite } from "./boundary.ts";

/** What the phone says when GitHub refused a write without saying why: what happened and what to do, never a status. */
export function refusalWords(status: number): string {
  if (status === 401 || status === 403) {
    return "GitHub didn't let this Worker do that. Check the GitHub App's access to this repo.";
  }
  if (status === 404 || status === 410) {
    return "GitHub can't find that. The PR or comment may have been deleted.";
  }
  if (status === 409 || status === 422) {
    return "GitHub didn't accept that, as the PR has changed. Refresh the PR and try again.";
  }
  if (status === 429) {
    return "GitHub is limiting requests. Try again in a few minutes.";
  }
  return "GitHub couldn't be reached. Try again in a minute.";
}

/** GitHub's own words from a refusal: its message, then each error's message, or its code where it has no words. */
export function gitHubReason(answer: unknown): string {
  const body = answer as { message?: unknown; errors?: unknown } | null;
  const errors = Array.isArray(body?.errors) ? body.errors : [];
  const details = errors.map((error) =>
    typeof error === "string"
      ? error
      : ((error as { message?: unknown; code?: unknown } | null)?.message ??
        (error as { code?: unknown } | null)?.code),
  );
  return [body?.message, ...details]
    .filter((part): part is string => typeof part === "string" && part !== "")
    .join(": ");
}
