/**
 * Per-user PR search index backed by Cloudflare D1 + SQLite FTS5.
 *
 * Rows are strictly scoped by `user_id` (`user:<GitHub user id>` in hosted mode, or the login /
 * `self` in self-hosted mode) so users only ever search PRs they have access to.
 *
 * Freshness comes from two zero-polling paths (webhook deliveries and PrIndex open-PR upserts) plus
 * a rate-limit-aware initial backfill (`backfillSearchIndex`) guarded by `rate-limit.ts`.
 */

import { type Env, githubLogin, isSet } from "./env.ts";
import { parseRepoFullName, type RepoFullName } from "./ids.ts";
import { gitHubReserveOf, limitsOf } from "./limits.ts";
import { heldBackoff, holdBackoff, newRateLimitState, observe, stops } from "./rate-limit.ts";

export type SearchPrState = "open" | "merged" | "closed";
export type SearchStateFilter = "all" | SearchPrState;

export interface SearchPrItem {
  repo: RepoFullName;
  number: number;
  title: string;
  state: SearchPrState;
  author: string;
  updated_at: string;
}

export interface SearchQueryOptions {
  query: string;
  state: SearchStateFilter;
  repo: RepoFullName | null;
  limit: number;
}

export interface SearchResponseBody {
  items: SearchPrItem[];
  indexed_count: number;
  backfilled_at: number | null;
  syncing: boolean;
  rate_limited_until: number | null;
}

export interface SearchSyncResult {
  synced: number;
  indexed_count: number;
  backfilled_at: number | null;
  rate_limited_until: number | null;
}

const DEFAULT_LIMIT = 30;
const MAX_LIMIT = 50;
const BACKFILL_PAGES = 3;
const BACKFILL_PAGE_SIZE = 100;
const BACKFILL_COOLDOWN_MS = 5 * 60_000;
const MAX_UPSERT_BATCH = 50;

const SCHEMA_STATEMENTS = [
  `CREATE TABLE IF NOT EXISTS pr_search_items (
    user_id TEXT NOT NULL,
    repo TEXT NOT NULL,
    number INTEGER NOT NULL,
    title TEXT NOT NULL,
    state TEXT NOT NULL,
    author TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    PRIMARY KEY (user_id, repo, number)
  )`,
  `CREATE INDEX IF NOT EXISTS idx_pr_search_user_updated
    ON pr_search_items (user_id, updated_at DESC)`,
  `CREATE INDEX IF NOT EXISTS idx_pr_search_user_state_updated
    ON pr_search_items (user_id, state, updated_at DESC)`,
  `CREATE VIRTUAL TABLE IF NOT EXISTS pr_search_fts USING fts5(
    title,
    repo,
    author,
    content='pr_search_items',
    content_rowid='rowid',
    tokenize='unicode61 remove_diacritics 2'
  )`,
  `CREATE TRIGGER IF NOT EXISTS pr_search_ai AFTER INSERT ON pr_search_items BEGIN
    INSERT INTO pr_search_fts(rowid, title, repo, author)
    VALUES (new.rowid, new.title, new.repo, new.author);
  END`,
  `CREATE TRIGGER IF NOT EXISTS pr_search_ad AFTER DELETE ON pr_search_items BEGIN
    INSERT INTO pr_search_fts(pr_search_fts, rowid, title, repo, author)
    VALUES ('delete', old.rowid, old.title, old.repo, old.author);
  END`,
  `CREATE TRIGGER IF NOT EXISTS pr_search_au AFTER UPDATE ON pr_search_items BEGIN
    INSERT INTO pr_search_fts(pr_search_fts, rowid, title, repo, author)
    VALUES ('delete', old.rowid, old.title, old.repo, old.author);
    INSERT INTO pr_search_fts(rowid, title, repo, author)
    VALUES (new.rowid, new.title, new.repo, new.author);
  END`,
  `CREATE TABLE IF NOT EXISTS pr_search_sync (
    user_id TEXT PRIMARY KEY,
    backfilled_at INTEGER NOT NULL DEFAULT 0,
    last_synced_at INTEGER NOT NULL DEFAULT 0,
    indexed_count INTEGER NOT NULL DEFAULT 0,
    rate_limited_until INTEGER
  )`,
];

const initializedDbs = new WeakSet<D1Database>();

/** Ensures the D1 search tables, indexes, and FTS5 triggers exist (once per isolate per binding). */
export async function ensureSearchSchema(db: D1Database, force = false): Promise<void> {
  if (!force && initializedDbs.has(db)) {
    return;
  }
  await db.batch(SCHEMA_STATEMENTS.map((sql) => db.prepare(sql)));
  initializedDbs.add(db);
}

/** Runs a D1 operation, re-creating the schema once if an empty/reset database reports a missing table. */
async function withSearchSchema<T>(db: D1Database, action: () => Promise<T>): Promise<T> {
  await ensureSearchSchema(db);
  try {
    return await action();
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    if (message.includes("no such table")) {
      await ensureSearchSchema(db, true);
      return action();
    }
    throw error;
  }
}

/** Stable per-user key matching `objectName(env)` so hosted users are strictly isolated. */
export function searchUserKey(env: Pick<Env, "SIGNED_IN_USER_ID" | "GITHUB_LOGIN">): string {
  if (isSet(env.SIGNED_IN_USER_ID)) {
    return `user:${env.SIGNED_IN_USER_ID}`;
  }
  return isSet(env.GITHUB_LOGIN) ? env.GITHUB_LOGIN : "self";
}

export function searchUserKeyForHostedId(userId: string): string {
  return `user:${userId}`;
}

/** Normalizes GitHub GraphQL or REST PR state fields into `open`, `merged`, or `closed`. */
export function normalizeSearchState(
  rawState: string | null | undefined,
  merged?: boolean | string | null,
): SearchPrState {
  if (merged === true || (typeof merged === "string" && merged.trim() !== "")) {
    return "merged";
  }
  const lowered = (rawState ?? "").trim().toLowerCase();
  if (lowered === "merged") {
    return "merged";
  }
  if (lowered === "closed") {
    return "closed";
  }
  return "open";
}

/**
 * Parses a user's search box input into a safe FTS5 MATCH query and optional PR number match.
 * Strips FTS5 syntax operators so untrusted input can never throw a syntax error.
 */
export function parseSearchInput(raw: string): {
  ftsQuery: string | null;
  prNumber: number | null;
} {
  const trimmed = raw.trim();
  if (!trimmed) {
    return { ftsQuery: null, prNumber: null };
  }
  const exactNumber = /^#?(\d{1,9})$/.exec(trimmed);
  if (exactNumber) {
    const parsed = Number(exactNumber[1]);
    if (Number.isSafeInteger(parsed) && parsed > 0) {
      return { ftsQuery: null, prNumber: parsed };
    }
  }
  const tokens = trimmed
    .split(/\s+/)
    .map((part) => part.replace(/^#/, "").replace(/[^a-zA-Z0-9_/-]/g, ""))
    .filter((part) => part.length > 0)
    .slice(0, 10);
  if (tokens.length === 0) {
    return { ftsQuery: null, prNumber: null };
  }
  const ftsQuery = tokens.map((token) => `"${token.replaceAll('"', "")}"*`).join(" ");
  return { ftsQuery, prNumber: null };
}

/** Parses and clamps `GET /prs/search` query string parameters. */
export function parseSearchQueryParams(params: URLSearchParams): SearchQueryOptions {
  const query = (params.get("q") ?? "").trim().slice(0, 200);
  const rawState = (params.get("state") ?? "all").trim().toLowerCase();
  const state: SearchStateFilter =
    rawState === "open" || rawState === "merged" || rawState === "closed" ? rawState : "all";
  const repo = parseRepoFullName(params.get("repo") ?? undefined);
  const rawLimit = Number(params.get("limit"));
  const limit =
    Number.isInteger(rawLimit) && rawLimit > 0 ? Math.min(rawLimit, MAX_LIMIT) : DEFAULT_LIMIT;
  return { query, state, repo, limit };
}

/** Extracts searchable PR metadata from a GitHub webhook payload when available (zero API calls). */
export function parseWebhookSearchItem(
  event: string | null,
  payload: unknown,
): SearchPrItem | null {
  if (!event || !payload || typeof payload !== "object") {
    return null;
  }
  const data = payload as {
    repository?: { full_name?: string };
    pull_request?: {
      number?: number;
      title?: string;
      state?: string;
      merged?: boolean;
      merged_at?: string | null;
      updated_at?: string;
      user?: { login?: string };
    };
    issue?: {
      number?: number;
      title?: string;
      state?: string;
      updated_at?: string;
      pull_request?: unknown;
      user?: { login?: string };
    };
  };
  const repo = parseRepoFullName(data.repository?.full_name);
  if (!repo) {
    return null;
  }
  const pr = data.pull_request;
  if (pr && typeof pr.number === "number") {
    const title = typeof pr.title === "string" ? pr.title.trim() : "";
    if (!title || pr.number <= 0) {
      return null;
    }
    return {
      repo,
      number: pr.number,
      title,
      state: normalizeSearchState(pr.state, pr.merged === true || pr.merged_at),
      author: pr.user?.login?.trim() || "unknown",
      updated_at:
        typeof pr.updated_at === "string" && pr.updated_at.trim() !== ""
          ? pr.updated_at
          : new Date().toISOString(),
    };
  }
  const issue = data.issue;
  if (event === "issue_comment" && issue?.pull_request && typeof issue.number === "number") {
    const title = typeof issue.title === "string" ? issue.title.trim() : "";
    if (!title || issue.number <= 0) {
      return null;
    }
    const mergedAt =
      typeof issue.pull_request === "object" && issue.pull_request !== null
        ? (issue.pull_request as { merged_at?: string | null }).merged_at
        : null;
    return {
      repo,
      number: issue.number,
      title,
      state: normalizeSearchState(issue.state, mergedAt),
      author: issue.user?.login?.trim() || "unknown",
      updated_at:
        typeof issue.updated_at === "string" && issue.updated_at.trim() !== ""
          ? issue.updated_at
          : new Date().toISOString(),
    };
  }
  return null;
}

/** Upserts PR metadata into D1 for one user and updates their indexed count. */
export async function upsertSearchItems(
  db: D1Database,
  userId: string,
  items: readonly SearchPrItem[],
  now = Date.now(),
): Promise<number> {
  if (items.length === 0) {
    return 0;
  }
  return withSearchSchema(db, async () => {
    const statement = db.prepare(
      `INSERT INTO pr_search_items (user_id, repo, number, title, state, author, updated_at)
       VALUES (?, ?, ?, ?, ?, ?, ?)
       ON CONFLICT(user_id, repo, number) DO UPDATE SET
         title = excluded.title,
         state = excluded.state,
         author = excluded.author,
         updated_at = excluded.updated_at`,
    );
    for (let i = 0; i < items.length; i += MAX_UPSERT_BATCH) {
      const chunk = items.slice(i, i + MAX_UPSERT_BATCH);
      await db.batch(
        chunk.map((item) =>
          statement.bind(
            userId,
            item.repo,
            item.number,
            item.title,
            item.state,
            item.author,
            item.updated_at,
          ),
        ),
      );
    }
    await refreshSyncCount(db, userId, now);
    return items.length;
  });
}

async function refreshSyncCount(db: D1Database, userId: string, now: number): Promise<number> {
  const row = await db
    .prepare("SELECT COUNT(*) AS cnt FROM pr_search_items WHERE user_id = ?")
    .bind(userId)
    .first<{ cnt: number }>();
  const count = Number(row?.cnt) || 0;
  await db
    .prepare(
      `INSERT INTO pr_search_sync (user_id, backfilled_at, last_synced_at, indexed_count)
       VALUES (?, 0, ?, ?)
       ON CONFLICT(user_id) DO UPDATE SET
         last_synced_at = excluded.last_synced_at,
         indexed_count = excluded.indexed_count`,
    )
    .bind(userId, now, count)
    .run();
  return count;
}

/** Removes all search rows for a user (used by Delete Account). */
export async function deleteSearchUser(db: D1Database, userId: string): Promise<void> {
  await withSearchSchema(db, async () => {
    await db.batch([
      db.prepare("DELETE FROM pr_search_items WHERE user_id = ?").bind(userId),
      db.prepare("DELETE FROM pr_search_sync WHERE user_id = ?").bind(userId),
    ]);
  });
}

/** Removes search rows for revoked/removed repositories for one user. */
export async function deleteSearchRepos(
  db: D1Database,
  userId: string,
  repos: readonly string[],
  now = Date.now(),
): Promise<void> {
  if (repos.length === 0) {
    return;
  }
  await withSearchSchema(db, async () => {
    const lowered = [...new Set(repos.map((r) => r.toLowerCase()))];
    const stmt = db.prepare("DELETE FROM pr_search_items WHERE user_id = ? AND LOWER(repo) = ?");
    await db.batch(lowered.map((repo) => stmt.bind(userId, repo)));
    await refreshSyncCount(db, userId, now);
  });
}

interface SyncMetaRow {
  backfilled_at: number;
  last_synced_at: number;
  indexed_count: number;
  rate_limited_until: number | null;
}

export async function readSearchSyncMeta(
  db: D1Database,
  userId: string,
): Promise<SyncMetaRow | null> {
  return withSearchSchema(db, () =>
    db
      .prepare(
        "SELECT backfilled_at, last_synced_at, indexed_count, rate_limited_until FROM pr_search_sync WHERE user_id = ?",
      )
      .bind(userId)
      .first<SyncMetaRow>(),
  );
}

/** Queries a user's D1 FTS5 PR search index. */
export async function querySearchIndex(
  db: D1Database,
  userId: string,
  options: SearchQueryOptions,
): Promise<SearchResponseBody> {
  return withSearchSchema(db, async () => {
    const { ftsQuery, prNumber } = parseSearchInput(options.query);

    const conditions: string[] = ["p.user_id = ?"];
    const bindings: unknown[] = [userId];

    if (options.state !== "all") {
      conditions.push("p.state = ?");
      bindings.push(options.state);
    }
    if (options.repo) {
      conditions.push("LOWER(p.repo) = ?");
      bindings.push(options.repo.toLowerCase());
    }
    if (prNumber !== null) {
      conditions.push("p.number = ?");
      bindings.push(prNumber);
    }

    let sql: string;
    if (ftsQuery) {
      conditions.push("pr_search_fts MATCH ?");
      bindings.push(ftsQuery);
      sql = `SELECT p.repo, p.number, p.title, p.state, p.author, p.updated_at
             FROM pr_search_fts
             JOIN pr_search_items p ON p.rowid = pr_search_fts.rowid
             WHERE ${conditions.join(" AND ")}
             ORDER BY p.updated_at DESC
             LIMIT ?`;
    } else {
      sql = `SELECT p.repo, p.number, p.title, p.state, p.author, p.updated_at
             FROM pr_search_items p
             WHERE ${conditions.join(" AND ")}
             ORDER BY p.updated_at DESC
             LIMIT ?`;
    }
    bindings.push(options.limit);

    const [rowsResult, meta] = await Promise.all([
      db
        .prepare(sql)
        .bind(...bindings)
        .all<SearchPrItem>(),
      readSearchSyncMeta(db, userId),
    ]);

    const items = (rowsResult.results ?? []).map((row) => ({
      repo: row.repo,
      number: Number(row.number),
      title: row.title,
      state: normalizeSearchState(row.state),
      author: row.author,
      updated_at: row.updated_at,
    }));

    return {
      items,
      indexed_count: Number(meta?.indexed_count) || items.length,
      backfilled_at: meta && meta.backfilled_at > 0 ? Number(meta.backfilled_at) : null,
      syncing: false,
      rate_limited_until: meta?.rate_limited_until ? Number(meta.rate_limited_until) : null,
    };
  });
}

interface GraphQLSearchPage {
  data?: {
    search?: {
      pageInfo?: { hasNextPage?: boolean; endCursor?: string | null };
      nodes?: Array<{
        __typename?: string;
        number?: number;
        title?: string;
        state?: string;
        updatedAt?: string;
        author?: { login?: string } | null;
        repository?: { nameWithOwner?: string } | null;
      } | null>;
    };
  };
}

const BACKFILL_QUERY = `query SearchBackfill($q: String!, $first: Int!, $after: String) {
  search(query: $q, type: ISSUE, first: $first, after: $after) {
    pageInfo { hasNextPage endCursor }
    nodes {
      __typename
      ... on PullRequest {
        number
        title
        state
        updatedAt
        author { login }
        repository { nameWithOwner }
      }
    }
  }
}`;

export interface BackfillOptions {
  force?: boolean;
  now?: number;
  fetcher?: typeof fetch;
  maxPages?: number;
}

/**
 * Rate-limit-aware initial backfill for one user using their own GitHub token.
 * Reads up to 3 pages (300 PRs) of `is:pr involves:<login> sort:updated-desc` via GraphQL,
 * checking `rate-limit.ts` before and after every call so interactive quota is always protected.
 */
export async function backfillSearchIndex(
  env: Env,
  options: BackfillOptions = {},
): Promise<SearchSyncResult> {
  const db = env.SEARCH_DB;
  if (!db) {
    return { synced: 0, indexed_count: 0, backfilled_at: null, rate_limited_until: null };
  }
  await ensureSearchSchema(db);
  const now = options.now ?? Date.now();
  const userId = searchUserKey(env);
  const existing = await readSearchSyncMeta(db, userId);

  if (
    !options.force &&
    existing &&
    existing.backfilled_at > 0 &&
    now - existing.backfilled_at < BACKFILL_COOLDOWN_MS
  ) {
    return {
      synced: 0,
      indexed_count: Number(existing.indexed_count) || 0,
      backfilled_at: Number(existing.backfilled_at),
      rate_limited_until: existing.rate_limited_until ? Number(existing.rate_limited_until) : null,
    };
  }

  const token = env.GITHUB_TOKEN;
  if (!isSet(token)) {
    return {
      synced: 0,
      indexed_count: Number(existing?.indexed_count) || 0,
      backfilled_at: existing?.backfilled_at ? Number(existing.backfilled_at) : null,
      rate_limited_until: null,
    };
  }

  const tokenKey = `search:${userId}`;
  const activeBackoff = heldBackoff(tokenKey, now);
  if (stops(activeBackoff, now, true)) {
    const until = activeBackoff?.until ?? null;
    await recordBackfillMeta(db, userId, existing?.backfilled_at ?? 0, now, until);
    return {
      synced: 0,
      indexed_count: Number(existing?.indexed_count) || 0,
      backfilled_at: existing?.backfilled_at ? Number(existing.backfilled_at) : null,
      rate_limited_until: until,
    };
  }

  const login = await githubLogin(env);
  const reserve = gitHubReserveOf(limitsOf(env));
  const rateState = newRateLimitState();
  const fetcher = options.fetcher ?? fetch;
  const maxPages = options.maxPages ?? BACKFILL_PAGES;

  const collected: SearchPrItem[] = [];
  let cursor: string | null = null;
  let rateLimitedUntil: number | null = null;

  for (let page = 0; page < maxPages; page += 1) {
    if (stops(rateState.backoff, now, true)) {
      rateLimitedUntil = rateState.backoff?.until ?? null;
      break;
    }
    const response = await fetcher("https://api.github.com/graphql", {
      method: "POST",
      headers: {
        Accept: "application/vnd.github+json",
        Authorization: `Bearer ${token}`,
        "Content-Type": "application/json",
        "User-Agent": "pr-viewer",
      },
      body: JSON.stringify({
        query: BACKFILL_QUERY,
        variables: {
          q: `is:pr involves:${login} sort:updated-desc`,
          first: BACKFILL_PAGE_SIZE,
          after: cursor,
        },
      }),
    });
    observe(rateState, response, now, reserve);
    if (rateState.backoff) {
      holdBackoff(tokenKey, rateState.backoff);
    }
    if (!response.ok) {
      if (rateState.backoff) {
        rateLimitedUntil = rateState.backoff.until;
      }
      break;
    }
    const body = (await response.json().catch(() => null)) as GraphQLSearchPage | null;
    const search = body?.data?.search;
    if (!search?.nodes) {
      break;
    }
    for (const node of search.nodes) {
      if (!node || node.__typename !== "PullRequest" || !node.number || !node.title) {
        continue;
      }
      const repo = parseRepoFullName(node.repository?.nameWithOwner);
      if (!repo) {
        continue;
      }
      collected.push({
        repo,
        number: node.number,
        title: node.title.trim(),
        state: normalizeSearchState(node.state),
        author: node.author?.login?.trim() || "unknown",
        updated_at: node.updatedAt || new Date(now).toISOString(),
      });
    }
    if (!search.pageInfo?.hasNextPage || !search.pageInfo.endCursor) {
      break;
    }
    cursor = search.pageInfo.endCursor;
  }

  if (collected.length > 0) {
    await upsertSearchItems(db, userId, collected, now);
  }
  const backfilledAt = rateLimitedUntil === null ? now : (existing?.backfilled_at ?? 0);
  const indexedCount = await recordBackfillMeta(db, userId, backfilledAt, now, rateLimitedUntil);
  return {
    synced: collected.length,
    indexed_count: indexedCount,
    backfilled_at: backfilledAt > 0 ? backfilledAt : null,
    rate_limited_until: rateLimitedUntil,
  };
}

async function recordBackfillMeta(
  db: D1Database,
  userId: string,
  backfilledAt: number,
  now: number,
  rateLimitedUntil: number | null,
): Promise<number> {
  const row = await db
    .prepare("SELECT COUNT(*) AS cnt FROM pr_search_items WHERE user_id = ?")
    .bind(userId)
    .first<{ cnt: number }>();
  const count = Number(row?.cnt) || 0;
  await db
    .prepare(
      `INSERT INTO pr_search_sync (user_id, backfilled_at, last_synced_at, indexed_count, rate_limited_until)
       VALUES (?, ?, ?, ?, ?)
       ON CONFLICT(user_id) DO UPDATE SET
         backfilled_at = excluded.backfilled_at,
         last_synced_at = excluded.last_synced_at,
         indexed_count = excluded.indexed_count,
         rate_limited_until = excluded.rate_limited_until`,
    )
    .bind(userId, backfilledAt, now, count, rateLimitedUntil)
    .run();
  return count;
}
