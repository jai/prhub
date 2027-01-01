// What Ask's tools say back, and the tools that only hand something to the Worker: no disk, no process, no SDK. The
// SDK wraps these handlers in read-tools.mjs.
import { cantAccess } from "./gate.mjs";
import { API, vetApiMethod, vetApiPath } from "./vet.mjs";

/** `text` with each secret given replaced by `[redacted]`; empty secrets are skipped. */
export function redact(text, secrets) {
  return secrets.reduce(
    (kept, secret) => (secret ? kept.split(secret).join("[redacted]") : kept),
    String(text),
  );
}

/** Recursively redacts secrets from every string inside a structured JSON value. */
export function redactDeep(value, secrets) {
  if (typeof value === "string") {
    return redact(value, secrets);
  }
  if (Array.isArray(value)) {
    return value.map((item) => redactDeep(item, secrets));
  }
  if (value !== null && typeof value === "object") {
    return Object.fromEntries(
      Object.entries(value).map(([key, item]) => [key, redactDeep(item, secrets)]),
    );
  }
  return value;
}

/**
 * The subscription's tokens: `CLAUDE_CODE_OAUTH_TOKEN` holds one, or several separated by commas or new lines, one per
 * Claude account. The Worker says which account a run uses (`account`), and moves to the next when one hits its limit.
 */
export function subscriptionTokens() {
  return (process.env.CLAUDE_CODE_OAUTH_TOKEN ?? "").split(/[\s,]+/).filter(Boolean);
}

/** Claude Code's environment for a run on account `account` (an index, wrapping round): its one token, alone. */
export function accountEnv(account) {
  const tokens = subscriptionTokens();
  const index = Number.isInteger(account) && tokens.length > 0 ? account % tokens.length : 0;
  return { ...process.env, CLAUDE_CODE_OAUTH_TOKEN: tokens[index] ?? "" };
}

/** The most characters one tool answer keeps, so one answer can't fill the context. */
export const KEPT = 60_000;

/** `text` cut at `KEPT` characters, saying where it was cut. */
export function cut(text) {
  return text.length > KEPT ? `${text.slice(0, KEPT)}\n[cut at ${KEPT} characters]` : text;
}

/** What a tool says back: cut, and with both tokens out of it. */
export function said(text, token) {
  return cut(redact(text, [token, ...subscriptionTokens()]));
}

/** One MCP tool answer. */
export const reply = (text, token, isError = false) => ({
  content: [{ type: "text", text: said(text, token) }],
  isError,
});

/** The most actions one turn takes on GitHub. */
export const ACTS = 10;

/** The most Linear comments one turn proposes. */
export const LINEAR_ACTS = 3;

/** draft_review: keeps the newest draft for the Worker, and posts nothing. */
export function draftReviewHandler(onDraft) {
  return async ({ event, body, comments }) => {
    onDraft({ event, body, comments });
    const lines = comments.length === 1 ? "1 line comment" : `${comments.length} line comments`;
    return reply(
      `Drafted: ${event} with ${lines}. Nothing is posted: the reviewer sees the draft under your answer and posts it. Say in one line what the draft does; don't repeat it.`,
      null,
    );
  };
}

/**
 * Why a `line` action isn't sent (jai/prhub#222), or null. A `line` is a standalone review of its own: GitHub notifies
 * the author for each one. So a turn sends one at most, and none after its review: comments that go together go in
 * one `review`'s `comments`, or in the pending review with `pending_add` and then `pending_submit`.
 */
export function heldLine(action, sent) {
  if (action?.kind !== "line") {
    return null;
  }
  if (sent.some((kind) => kind === "review" || kind === "pending_submit")) {
    return "Not sent: this turn's review is already submitted, and a line comment now is a separate notification to the author. Say that the comment wasn't posted, and offer to post it in a new review with the others.";
  }
  if (sent.includes("line")) {
    return 'Not sent: each line comment is its own notification to the author. Send all of this turn\'s inline comments together in one {"kind":"review","event":"COMMENT",…,"comments":[…]}, or add each with pending_add and then pending_submit.';
  }
  return null;
}

/**
 * github_act: when the Worker accepts live calls (`askGitHub`), executes the action immediately as the reviewer and
 * returns the live GitHub result/URL; otherwise queues it for the Worker to run after the turn. A turn's line comments
 * that would each notify the author are held (`heldLine`).
 */
export function actHandler(onAct, askGitHub = null) {
  const sent = [];
  return async ({ action }) => {
    const held = heldLine(action, sent);
    if (held) {
      return reply(held, null, true);
    }
    sent.push(action?.kind);
    if (askGitHub) {
      try {
        const { text, isError } = await askGitHub({ action }, "github_act");
        return reply(String(text ?? ""), null, isError === true);
      } catch (error) {
        return reply(`GitHub action failed: ${error?.message ?? error}`, null, true);
      }
    }
    onAct(action);
    return reply(
      "Queued: it goes to GitHub as the reviewer when your turn ends, and the chat shows the result. Don't say it is done yet.",
      null,
    );
  };
}

/**
 * linear_act: when `post` is true (or `autoApprove` is true and `post` is not explicitly false), posts the comment
 * immediately via the Worker with `@Name` mentions resolved; otherwise proposes a 1-tap card for the reviewer to
 * confirm from the phone.
 */
export function linearActHandler(onLinear, askWorker = null, autoApprove = false) {
  return async ({ issue, body, post }) => {
    const key = issue.toUpperCase();
    const shouldPost = post === true || (autoApprove === true && post !== false);
    if (shouldPost) {
      if (!askWorker) {
        return reply("Direct Linear posting requires Worker support.", null, true);
      }
      try {
        const { text, isError } = await askWorker({ tool: "comment", issue: key, body }, "linear");
        return reply(String(text ?? ""), null, isError === true);
      } catch (error) {
        return reply(`Linear could not be reached: ${error?.message ?? error}`, null, true);
      }
    }
    onLinear({ issue: key, body });
    return reply(
      `Proposed: a comment on ${key}. Nothing is posted: the reviewer sees it under your answer and posts it. Say in one line what it asks; don't say it is posted.`,
      null,
    );
  };
}

/**
 * linear_issue, linear_search, and linear_api: executed in the Worker with the reviewer's own Linear key (`askWorker`).
 * The container never holds the key.
 */
export function linearReadHandler(askWorker, tool) {
  return async (input) => {
    const asked =
      tool === "issue"
        ? { tool, key: input.key.toUpperCase(), ...(input.comments ? { comments: true } : {}) }
        : tool === "graphql"
          ? {
              tool: "graphql",
              query: input.query,
              ...(input.variables !== undefined ? { variables: input.variables } : {}),
            }
          : { tool: "search", text: input.text };
    try {
      const { text, isError } = await askWorker(asked, "linear");
      return reply(String(text ?? ""), null, isError === true);
    } catch (error) {
      return reply(`Linear could not be read: ${error?.message ?? error}`, null, true);
    }
  };
}

/**
 * github_api: one request on GitHub's REST or GraphQL API. GET with a local read-only token runs directly here; write
 * methods (POST/PUT/PATCH/DELETE) and fallback GETs run in the Worker with the reviewer's configured GitHub token.
 * When `readOnlyOnly` is true (background `/check`), any non-GET method is refused immediately.
 */
export function githubApiHandler({ token, prRepo, askGitHub = null, readOnlyOnly = false }) {
  return async ({ path, method = "GET", body }) => {
    const refused = vetApiPath(path) ?? vetApiMethod(method);
    if (refused) {
      return reply(refused, token, true);
    }
    if (readOnlyOnly && method !== "GET") {
      return reply(
        "Only GET requests are allowed on github_api during read-only checks.",
        token,
        true,
      );
    }
    if (method !== "GET" || !token) {
      if (!askGitHub) {
        return reply(
          method !== "GET"
            ? "GitHub API writes require Worker support."
            : "No GitHub token is configured for API reads.",
          token,
          true,
        );
      }
      try {
        const { text, isError } = await askGitHub(
          { method, path, ...(body !== undefined ? { body } : {}) },
          "github",
        );
        return reply(String(text ?? ""), token, isError === true);
      } catch (error) {
        return reply(`GitHub could not be reached: ${error?.message ?? error}`, token, true);
      }
    }
    try {
      const response = await fetch(new URL(path, API), {
        method: "GET",
        redirect: "manual",
        signal: AbortSignal.timeout(60_000),
        headers: {
          Accept: "application/vnd.github+json",
          Authorization: `Bearer ${token}`,
          "User-Agent": "prhub-ask",
          "X-GitHub-Api-Version": "2022-11-28",
        },
      });
      const where = response.headers.get("location");
      const text = where ? `Redirected to ${where}` : await response.text();
      const named = /^\/repos\/([^/?]+\/[^/?]+)/.exec(path)?.[1];
      const denied =
        (response.status === 404 || response.status === 403) && named && named !== prRepo
          ? `\n${cantAccess(named)}`
          : "";
      return reply(`HTTP ${response.status}\n${text}${denied}`, token, !response.ok);
    } catch (error) {
      return reply(`GitHub could not be reached: ${error?.message ?? error}`, token, true);
    }
  };
}
