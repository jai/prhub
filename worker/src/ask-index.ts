// Per-PR Ask AI chat index kept inside `PrIndex`'s SQLite so `GET /prs` never makes N+1 R2 reads. Updated live when a
// user sends an Ask message (`markAskChat`) and backfilled/reconciled from R2 `ask/` key metadata via bounded `list()`.
import { parseRepoFullName, prId, type PrId } from "./ids.ts";
import type { LimitSql } from "./limit-counter.ts";

const ASK_OBJECT = /^ask\/([\w.-]+)\/([\w.-]+)\/(\d+)\.json$/;

/** Ask activity entries for PRs no longer held in `pull_requests` expire after this long. */
export const ASK_CHAT_ACTIVITY_KEPT_MS = 30 * 86_400_000;
/** Hard page cap on R2 prefix listing so a single backfill/reconcile stays bounded. */
export const MAX_ASK_LIST_PAGES = 5;

export function createAskChatActivityTable(sql: LimitSql): void {
  sql.exec(
    "CREATE TABLE IF NOT EXISTS ask_chat_activity (pr_id TEXT PRIMARY KEY, at INTEGER NOT NULL)",
  );
}

/** Parses an R2 key under `prefix` (`ask/<owner>/<repo>/<number>.json`) into its `PrId`; null for anything else. */
export function askChatPrOfKey(key: string, prefix: string): PrId | null {
  if (!key.startsWith(prefix)) {
    return null;
  }
  const match = ASK_OBJECT.exec(key.slice(prefix.length));
  const repo = match && parseRepoFullName(`${match[1]}/${match[2]}`);
  if (!match || !repo) {
    return null;
  }
  const number = Number(match[3]);
  return Number.isSafeInteger(number) && number > 0 ? prId(repo, number) : null;
}

/** Records Ask AI activity on `id` at `at` (epoch ms), keeping the newest timestamp. Returns true if stored state grew. */
export function recordAskChat(sql: LimitSql, id: PrId, at: number): boolean {
  const key = id.toLowerCase();
  const existing = sql
    .exec<{ at: number }>("SELECT at FROM ask_chat_activity WHERE pr_id = ?", key)
    .toArray()[0];
  if (existing && existing.at >= at) {
    return false;
  }
  sql.exec(
    `INSERT INTO ask_chat_activity (pr_id, at) VALUES (?, ?)
    ON CONFLICT (pr_id) DO UPDATE SET at = MAX(at, excluded.at)`,
    key,
    at,
  );
  return true;
}

/** The person lost this repo: its Ask chat activity markers go now. */
export function forgetAskChatActivityOf(sql: LimitSql, repo: string): void {
  sql.exec(
    "DELETE FROM ask_chat_activity WHERE lower(substr(pr_id, 1, ?)) = lower(?)",
    repo.length + 1,
    `${repo}#`,
  );
}

/** Drops stale Ask chat markers for PRs no longer held in `pull_requests`. Answers how many went. */
export function pruneAskChatActivity(sql: LimitSql, now: number): number {
  return sql
    .exec(
      `DELETE FROM ask_chat_activity WHERE at < ? AND NOT EXISTS (SELECT 1 FROM pull_requests p
    WHERE lower(p.id) = ask_chat_activity.pr_id) RETURNING pr_id`,
      now - ASK_CHAT_ACTIVITY_KEPT_MS,
    )
    .toArray().length;
}

type ListBucket = Pick<R2Bucket, "list">;

export interface AskSyncResult {
  scanned: number;
  updated: number;
  truncated: boolean;
}

/**
 * Reconciles existing `ask/` objects in R2 using metadata from `bucket.list()` alone (zero `get()` calls). Every
 * `ask/<owner>/<repo>/<number>.json` object is written only after a user sends a message, so key presence + `uploaded`
 * timestamp accurately reflect existing Ask chats without N+1 object reads.
 */
export async function syncAskChatsFromR2(
  sql: LimitSql,
  bucket: ListBucket,
  prefix: string,
  maxPages = MAX_ASK_LIST_PAGES,
): Promise<AskSyncResult> {
  const askPrefix = `${prefix}ask/`;
  let cursor: string | undefined;
  let scanned = 0;
  let updated = 0;
  let truncated = false;
  for (let page = 0; page < maxPages; page += 1) {
    const listed = await bucket.list({ prefix: askPrefix, cursor, limit: 1_000 });
    for (const object of listed.objects) {
      scanned += 1;
      const id = askChatPrOfKey(object.key, prefix);
      if (id && recordAskChat(sql, id, object.uploaded.getTime())) {
        updated += 1;
      }
    }
    if (!listed.truncated) {
      truncated = false;
      break;
    }
    truncated = true;
    cursor = listed.cursor;
  }
  return { scanned, updated, truncated };
}
