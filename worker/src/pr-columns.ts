import type { LimitSql } from "./limit-counter.ts";

/** The columns `pull_requests` gained after it was first made, each added alone, so any older table catches up. */
const ADDED_COLUMNS: [name: string, type: string][] = [
  ["version", "TEXT NOT NULL DEFAULT ''"],
  ["status", "TEXT"],
  ["key_lines_queued", "TEXT"],
  ["key_lines_ready", "TEXT"],
  ["key_lines_tried_at", "INTEGER"],
  ["detail_version", "TEXT"],
  ["ticket", "TEXT"],
  ["ticket_keys", "TEXT"],
  ["tickets", "TEXT"],
  /** `.policy.yml`'s people decision at the last full read, as JSON; NULL before it was kept (`check-refresh.ts`). */
  ["people", "TEXT"],
  /** When that full read ran: a checks-only read trusts `people` for the policy TTL alone. */
  ["people_at", "INTEGER"],
  /** Stack membership from the repo's full open-PR graph (`stacks.ts`), as JSON; NULL when not stacked. */
  ["stack", "TEXT"],
  /** Deterministic dedup key of the last enqueued/completed change-request AI check (`change-request.ts`). */
  ["change_request_key", "TEXT"],
  /** Compact lifecycle/verdict JSON (`ChangeRequestCheckSummary`) for `change_request_key`. */
  ["change_request_state", "TEXT"],
  /** Epoch ms when the latest change-request AI check attempt was enqueued. */
  ["change_request_tried_at", "INTEGER"],
  /** Attempt counter for `change_request_key` so a failing check never loops. */
  ["change_request_attempts", "INTEGER"],
];

export function addMissingColumns(sql: LimitSql): void {
  const have = new Set(
    sql
      .exec<{ name: string }>("PRAGMA table_info(pull_requests)")
      .toArray()
      .map(({ name }) => name),
  );
  for (const [name, type] of ADDED_COLUMNS) {
    if (!have.has(name)) {
      sql.exec(`ALTER TABLE pull_requests ADD COLUMN ${name} ${type}`);
    }
  }
}
