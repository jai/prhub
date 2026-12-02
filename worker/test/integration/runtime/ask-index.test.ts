import { env } from "cloudflare:workers";
import { runInDurableObject } from "cloudflare:test";
import { expect, test } from "vitest";
import type { Env } from "../../../src/env.ts";
import worker from "../../../src/index.ts";
import { prId, repoOf, shaOf } from "../../../src/ids.ts";
import { authorization } from "./values.ts";

const HEAD = shaOf("504754b2bc3ce5db892dde980e4bc83b60ff7a68");

function openStatus(list: "review" | "reviewed" | "mine", review = "required") {
  return {
    list,
    author: "mona",
    checks: "passing",
    review,
    merge: "clean",
    jaiReview: null,
    jaiReviewedAt: null,
    draft: false,
  };
}

test("PrIndex backfills askChatAt once from R2 ask/ metadata and updates live via markAskChat", async () => {
  const index = env.PR_INDEX.getByName("ask-chat-backfill");
  const web = repoOf("acme/web");
  const api = repoOf("acme/api");
  const id1 = prId(web, 412);
  const id2 = prId(api, 88);

  // Pre-seed an existing Ask record in R2 before PrIndex has ever synced ask_chat_activity.
  await env.DIFFS.put(
    "ask/acme/web/412.json",
    JSON.stringify({
      kind: "subscription",
      session: null,
      head: HEAD,
      messages: [{ id: "m1", role: "you", text: "Does retry deduplicate?", anchor: null }],
      workingSince: null,
      problem: null,
      costCents: null,
      model: null,
    }),
  );

  await runInDurableObject(index, (_instance, state) => {
    state.storage.sql.exec(
      `INSERT INTO pull_requests (id, repo, number, title, head, revision, list, updated_at, version, detail_version, status, changed_at, diff_state, diff_tried_at)
       VALUES (?, 'acme/web', 412, 'Retry failed checkout', ?, ?, 'review', '2026-11-06T08:00:00Z', 'v1', 'dv1', ?, ?, 'ready', 0),
              (?, 'acme/api', 88, 'Rate-limit reset endpoint', ?, ?, 'review', '2026-11-06T07:00:00Z', 'v1', 'dv1', ?, ?, 'ready', 0)`,
      id1,
      HEAD,
      `${HEAD}-main`,
      JSON.stringify(openStatus("review")),
      Date.now(),
      id2,
      HEAD,
      `${HEAD}-main`,
      JSON.stringify(openStatus("review")),
      Date.now(),
    );
  });

  const first = await index.rows();
  const byId = new Map(first.prs.map((row) => [`${row.repo}#${row.number}`, row]));
  expect(byId.get("acme/web#412")?.askChatAt).toEqual(expect.any(String));
  expect(byId.get("acme/api#88")?.askChatAt).toBeUndefined();

  // Marking a live Ask chat immediately exposes askChatAt without touching R2 again.
  const markedAt = Date.parse("2026-11-06T09:30:00.000Z");
  await index.markAskChat(prId(repoOf("ACME/API"), 88), markedAt);

  const second = await index.rows();
  const byIdAfter = new Map(second.prs.map((row) => [`${row.repo}#${row.number}`, row]));
  expect(byIdAfter.get("acme/api#88")?.askChatAt).toBe("2026-11-06T09:30:00.000Z");
});

test("POST /prs/{owner}/{repo}/{n}/ask records askChatAt on the PR row immediately", async () => {
  const repo = repoOf("acme/mobile");
  const id = prId(repo, 57);
  const index = env.PR_INDEX.getByName("self");

  await runInDurableObject(index, (_instance, state) => {
    state.storage.sql.exec("DELETE FROM pull_requests");
    state.storage.sql.exec("DELETE FROM ask_chat_activity");
    state.storage.sql.exec(
      `INSERT INTO pull_requests (id, repo, number, title, head, revision, list, updated_at, version, detail_version, status, changed_at, diff_state, diff_tried_at)
       VALUES (?, 'acme/mobile', 57, 'Keep cart across relaunch', ?, ?, 'review', '2026-11-06T08:00:00Z', 'v1', 'dv1', ?, ?, 'ready', 0)`,
      id,
      HEAD,
      `${HEAD}-main`,
      JSON.stringify(openStatus("review")),
      Date.now(),
    );
  });

  const askEnv: Env = {
    ...(env as unknown as Env),
    GITHUB_LOGIN: "",
    AI_ON_API_KEY: "on",
    ANTHROPIC_API_KEY: "k",
    ASK_AGENT_ID: "a",
    ASK_ENVIRONMENT_ID: "e",
    ASK_VAULT_ID: "v",
    ASK_CREDENTIAL_ID: "c",
    AI_JOBS: {
      idFromName: (name: string) => name,
      get: () => ({
        queueAsk: async (stored: unknown) => ({
          chat: null,
          queued: stored ? [stored] : [],
        }),
      }),
    } as unknown as Env["AI_JOBS"],
  };
  const ctx = {
    waitUntil() {},
    passThroughOnException() {},
    props: {},
  } as unknown as ExecutionContext;

  const response = await worker.fetch(
    new Request("https://example.invalid/prs/acme/mobile/57/ask", {
      method: "POST",
      headers: {
        ...authorization,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        question: "Is cart persistence atomic?",
        head: HEAD,
        client_ref: "ask-ref-1",
      }),
    }),
    askEnv,
    ctx,
  );
  expect(response.status).toBe(202);

  const listed = await index.rows();
  const row = listed.prs.find((one) => one.repo === "acme/mobile" && one.number === 57);
  expect(row?.askChatAt).toEqual(expect.any(String));
});
