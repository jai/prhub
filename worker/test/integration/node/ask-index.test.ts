import assert from "node:assert/strict";
import { test } from "vitest";
import {
  ASK_CHAT_ACTIVITY_KEPT_MS,
  createAskChatActivityTable,
  forgetAskChatActivityOf,
  pruneAskChatActivity,
  recordAskChat,
  syncAskChatsFromR2,
} from "../../../src/ask-index.ts";
import { prId, repoOf } from "../../../src/ids.ts";
import { memorySql } from "../../support/memory-sql.ts";

test("recordAskChat stores case-insensitively and keeps the newest timestamp", () => {
  const sql = memorySql();
  createAskChatActivityTable(sql);
  const upper = prId(repoOf("Acme/Web"), 12);
  const lower = prId(repoOf("acme/web"), 12);

  assert.equal(recordAskChat(sql, upper, 1_000), true);
  assert.equal(recordAskChat(sql, lower, 900), false);
  assert.equal(recordAskChat(sql, lower, 2_000), true);

  const rows = sql
    .exec<{ pr_id: string; at: number }>("SELECT pr_id, at FROM ask_chat_activity")
    .toArray();
  assert.deepEqual(rows, [{ pr_id: "acme/web#12", at: 2_000 }]);
});

test("syncAskChatsFromR2 lists ask/ metadata without get() calls and respects page bounds", async () => {
  const sql = memorySql();
  createAskChatActivityTable(sql);
  const listCalls: { prefix?: string; cursor?: string }[] = [];
  const pages = [
    {
      objects: [
        { key: "users/7/ask/acme/web/10.json", uploaded: new Date(10_000) },
        { key: "users/7/ask/ignored.txt", uploaded: new Date(11_000) },
      ],
      truncated: true,
      cursor: "p2",
    },
    {
      objects: [{ key: "users/7/ask/acme/api/20.json", uploaded: new Date(20_000) }],
      truncated: true,
      cursor: "p3",
    },
    {
      objects: [{ key: "users/7/ask/acme/mobile/30.json", uploaded: new Date(30_000) }],
      truncated: false,
      cursor: undefined,
    },
  ];
  const bucket = {
    async list(options?: R2ListOptions) {
      listCalls.push({ prefix: options?.prefix, cursor: options?.cursor });
      const page = pages[listCalls.length - 1];
      return page as unknown as R2Objects;
    },
  };

  const bounded = await syncAskChatsFromR2(sql, bucket, "users/7/", 2);
  assert.deepEqual(bounded, { scanned: 3, updated: 2, truncated: true });
  assert.deepEqual(listCalls, [
    { prefix: "users/7/ask/", cursor: undefined },
    { prefix: "users/7/ask/", cursor: "p2" },
  ]);

  const rows = sql
    .exec<{ pr_id: string; at: number }>("SELECT pr_id, at FROM ask_chat_activity ORDER BY pr_id")
    .toArray();
  assert.deepEqual(rows, [
    { pr_id: "acme/api#20", at: 20_000 },
    { pr_id: "acme/web#10", at: 10_000 },
  ]);
});

test("forgetAskChatActivityOf and pruneAskChatActivity remove only matching or stale unlisted rows", () => {
  const sql = memorySql();
  createAskChatActivityTable(sql);
  sql.exec("CREATE TABLE pull_requests (id TEXT PRIMARY KEY)");
  sql.exec("INSERT INTO pull_requests (id) VALUES ('acme/web#1')");

  const now = 100 * 86_400_000;
  recordAskChat(sql, prId(repoOf("acme/web"), 1), now - ASK_CHAT_ACTIVITY_KEPT_MS - 1);
  recordAskChat(sql, prId(repoOf("acme/web"), 2), now - ASK_CHAT_ACTIVITY_KEPT_MS - 1);
  recordAskChat(sql, prId(repoOf("acme/web"), 3), now - 1_000);
  recordAskChat(sql, prId(repoOf("acme/api"), 4), now - 1_000);

  // Stale unlisted PR (#2) is pruned; held PR (#1) and fresh unlisted PRs (#3, #4) stay.
  assert.equal(pruneAskChatActivity(sql, now), 1);

  // Dropping acme/api removes #4 without affecting acme/web.
  forgetAskChatActivityOf(sql, "ACME/API");
  const remaining = sql
    .exec<{ pr_id: string }>("SELECT pr_id FROM ask_chat_activity ORDER BY pr_id")
    .toArray()
    .map((row) => row.pr_id);
  assert.deepEqual(remaining, ["acme/web#1", "acme/web#3"]);
});
