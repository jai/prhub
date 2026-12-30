import { env, exports } from "cloudflare:workers";
import { runInDurableObject } from "cloudflare:test";
import { expect, test, vi } from "vitest";
import { type Env, prIndex, scopedKey } from "../../../src/env.ts";
import worker from "../../../src/index.ts";
import { prId, repoOf, shaOf } from "../../../src/ids.ts";
import { aiKey } from "../../../src/models.ts";
import { authorization } from "./values.ts";

const HEAD = shaOf("504754b2bc3ce5db892dde980e4bc83b60ff7a68");
const CHECK_KEY = "0000000000000001";
const OTHER_KEY = "0000000000000002";

test("PrIndex exposes checking/ready/failed change-request state for matching checkKey and ignores stale finishes", async () => {
  const index = prIndex(env as unknown as Env);
  const repo = repoOf("acme/app");
  const id = prId(repo, 7);
  const status = {
    list: "review",
    author: "alex",
    checks: "passing",
    review: "changes_requested",
    merge: "blocked",
    jaiReview: "changes_requested",
    jaiReviewedAt: "2026-11-06T05:00:00Z",
    requestedAt: "2026-11-06T08:00:00Z",
    reviewDueAt: "2026-11-07T08:00:00Z",
    draft: false,
    changeRequest: {
      requestedAt: "2026-11-06T05:00:00Z",
      reRequested: true,
      reRequestedAt: "2026-11-06T08:00:00Z",
      checkKey: CHECK_KEY,
    },
  };
  await runInDurableObject(index, (_instance, state) => {
    state.storage.sql.exec(
      `INSERT INTO pull_requests (id, repo, number, title, head, revision, list, updated_at, version, detail_version, status, changed_at, diff_state, diff_tried_at)
       VALUES (?, 'acme/app', 7, 'Add retry cap', ?, ?, 'review', '2026-11-06T08:00:00Z', 'v1', 'dv1', ?, ?, 'ready', 0)`,
      id,
      HEAD,
      `${HEAD}-main`,
      JSON.stringify(status),
      Date.now(),
    );
  });

  await index.changeRequestCheckQueued(id, CHECK_KEY, Date.now());
  let listed = await index.rows();
  expect(listed.prs[0]?.status?.changeRequest?.check).toEqual({ status: "checking" });

  // A late finish from an older checkKey must not overwrite the active key.
  await index.changeRequestCheckFinished(id, OTHER_KEY, {
    status: "ready",
    verdict: "not_addressed",
    summary: "Old verdict",
    checkedAt: "2026-11-06T08:01:00Z",
  });
  listed = await index.rows();
  expect(listed.prs[0]?.status?.changeRequest?.check).toEqual({ status: "checking" });

  // Matching key updates the row cleanly.
  await index.changeRequestCheckFinished(id, CHECK_KEY, {
    status: "ready",
    verdict: "not_addressed",
    pointCount: 2,
    summary: "Added retry cap and test.",
    checkedAt: "2026-11-06T08:02:00Z",
  });
  listed = await index.rows();
  expect(listed.prs[0]?.status?.changeRequest?.check).toEqual({
    status: "ready",
    verdict: "not_addressed",
    pointCount: 2,
    summary: "Added retry cap and test.",
    checkedAt: "2026-11-06T08:02:00Z",
  });

  // A pre-upgrade ready row must be corrected by the list read alone.
  const cachedKey = aiKey({
    kind: "change_request_check",
    repo,
    number: 7,
    head: HEAD,
    checkKey: CHECK_KEY,
    requestedChangesAt: status.changeRequest.requestedAt,
    reRequestedAt: status.changeRequest.reRequestedAt,
  });
  const oldSummary = {
    status: "ready",
    verdict: "addressed",
    summary: "All requested changes were addressed.",
    checkedAt: "2026-11-06T08:02:00Z",
  };
  await env.DIFFS.put(
    cachedKey,
    JSON.stringify({
      ...oldSummary,
      head: HEAD,
      checkKey: CHECK_KEY,
      items: [
        { point: "Cap retries", status: "fixed", note: "Added cap." },
        { point: "Test retries", status: "open", note: "No test." },
      ],
    }),
  );
  const seedLegacyRow = (summary: typeof oldSummary) =>
    runInDurableObject(index, (_instance, state) => {
      state.storage.sql.exec(
        "UPDATE pull_requests SET change_request_state = ? WHERE id = ?",
        JSON.stringify(summary),
        id,
      );
    });
  await seedLegacyRow({ ...oldSummary, checkedAt: "2026-11-06T08:01:00Z" });
  const info = vi.spyOn(console, "info").mockImplementation(() => {});
  await runInDurableObject(index, (_instance, state) => {
    state.storage.sql.exec(`
      CREATE TRIGGER reject_repair BEFORE UPDATE OF change_request_state ON pull_requests
      BEGIN SELECT RAISE(ABORT, 'repair unavailable'); END
    `);
  });
  const response = await exports.default.fetch("https://prhub.test/prs", {
    headers: authorization,
  });
  expect(response.status).toBe(200);
  expect(await response.json()).toMatchObject({
    prs: [{ status: { changeRequest: { check: { verdict: "unclear" } } } }],
  });
  expect(await index.events(5)).toContainEqual(
    expect.objectContaining({ kind: "change_request_repair_failed" }),
  );
  expect(info).not.toHaveBeenCalled();
  await runInDurableObject(index, (_instance, state) => {
    state.storage.sql.exec("DROP TRIGGER reject_repair");
  });
  const corrected = (await index.rows()).prs[0]?.status?.changeRequest?.check;
  expect(corrected).toMatchObject({
    status: "ready",
    verdict: "partly_fixed",
    summary: "Some requested changes were addressed.",
    checkedAt: oldSummary.checkedAt,
  });
  await env.DIFFS.delete(cachedKey);
  expect((await index.rows()).prs[0]?.status?.changeRequest?.check).toEqual(corrected);
  expect(info.mock.calls).toEqual([
    ["change_request_repair_succeeded", { rows_repaired: 1, rows_skipped: 0 }],
  ]);

  await seedLegacyRow({ ...oldSummary, summary: "A retry cap was added." });
  expect((await index.rows()).prs[0]?.status?.changeRequest?.check).toMatchObject({
    verdict: "unclear",
    summary: "A retry cap was added.",
    pointCount: null,
  });

  // The actor must read the signed-in person's object, never the self-hosted copy with the same PR and key.
  await index.bindUser(1234);
  await seedLegacyRow(oldSummary);
  const hostedKey = scopedKey({ SIGNED_IN_USER_ID: "1234" }, cachedKey);
  await env.DIFFS.put(
    hostedKey,
    JSON.stringify({
      ...oldSummary,
      head: HEAD,
      checkKey: CHECK_KEY,
      items: [{ point: "Test retries", status: "unclear", note: "No evidence." }],
    }),
  );
  expect((await index.rows()).prs[0]?.status?.changeRequest?.check).toMatchObject({
    verdict: "unclear",
    pointCount: 1,
    summary: "Could not determine whether the requested changes were addressed.",
  });
});

test("GET /prs/.../change-request-check validates inputs, enqueues once on miss, returns cached 200, and supports retry=1", async () => {
  const enqueued: unknown[] = [];
  const checkEnv: Env = {
    ...(env as unknown as Env),
    AI_ON_API_KEY: "on",
    ANTHROPIC_API_KEY: "k",
    AI_JOBS: {
      idFromName: (name: string) => name,
      get: () => ({
        enqueue: async (job: unknown) => {
          enqueued.push(job);
        },
      }),
    } as unknown as Env["AI_JOBS"],
  };
  const ctx = {
    waitUntil() {},
    passThroughOnException() {},
    props: {},
  } as unknown as ExecutionContext;

  const badKey = await worker.fetch(
    new Request(
      `https://prhub.test/prs/acme/app/7/change-request-check?head=${HEAD}&key=not-valid`,
      { headers: authorization },
    ),
    checkEnv,
    ctx,
  );
  expect(badKey.status).toBe(400);

  const miss = await worker.fetch(
    new Request(
      `https://prhub.test/prs/acme/app/7/change-request-check?head=${HEAD}&key=${CHECK_KEY}&requestedAt=2026-11-06T05:00:00Z&reRequestedAt=2026-11-06T08:00:00Z`,
      { headers: authorization },
    ),
    checkEnv,
    ctx,
  );
  expect(miss.status).toBe(202);
  expect(await miss.json()).toEqual({ status: "checking" });
  expect(enqueued.length).toBe(1);

  const r2Key = aiKey({
    kind: "change_request_check",
    repo: repoOf("acme/app"),
    number: 7,
    head: HEAD,
    checkKey: CHECK_KEY,
    requestedChangesAt: "2026-11-06T05:00:00Z",
    reRequestedAt: "2026-11-06T08:00:00Z",
  });
  const cachedResult = {
    verdict: "not_addressed",
    summary: "Added retry cap and unit test.",
    items: [
      {
        point: "Cap retries at 3",
        status: "fixed",
        note: "Added MAX_RETRIES = 3 in src/retry.ts.",
      },
    ],
    checkedAt: "2026-11-06T08:02:00Z",
    head: HEAD,
    checkKey: CHECK_KEY,
    requestedChangesAt: "2026-11-06T05:00:00Z",
    reRequestedAt: "2026-11-06T08:00:00Z",
    tokens: { input: 500, output: 100 },
    model: "claude-sonnet-5-5",
    effort: "high",
    costCents: 0.2,
  };
  await env.DIFFS.put(r2Key, JSON.stringify(cachedResult));

  const hit = await worker.fetch(
    new Request(
      `https://prhub.test/prs/acme/app/7/change-request-check?head=${HEAD}&key=${CHECK_KEY}`,
      { headers: authorization },
    ),
    checkEnv,
    ctx,
  );
  expect(hit.status).toBe(200);
  expect(await hit.json()).toEqual({ ...cachedResult, verdict: "addressed" });
  expect(enqueued.length).toBe(1);

  // A failed list update must not leak the old verdict into the detail response.
  const unavailableIndex: Env = {
    ...checkEnv,
    PR_INDEX: {
      idFromName: () => CHECK_KEY,
      get: () => ({
        changeRequestCheckFinished: () => Promise.reject(new Error("Index unavailable")),
      }),
    } as unknown as Env["PR_INDEX"],
  };
  const offline = await worker.fetch(
    new Request(
      `https://prhub.test/prs/acme/app/7/change-request-check?head=${HEAD}&key=${CHECK_KEY}`,
      { headers: authorization },
    ),
    unavailableIndex,
    ctx,
  );
  expect(await offline.json()).toEqual({ ...cachedResult, verdict: "addressed" });

  const retried = await worker.fetch(
    new Request(
      `https://prhub.test/prs/acme/app/7/change-request-check?head=${HEAD}&key=${CHECK_KEY}&retry=1`,
      { headers: authorization },
    ),
    checkEnv,
    ctx,
  );
  expect(retried.status).toBe(202);
  expect(enqueued.length).toBe(2);
});

test("queueChangeRequestChecks deduplicates per checkKey, hydrates R2 cache, and caps stale retries", async () => {
  const index = env.PR_INDEX.getByName("change-request-queue-dedupe");
  const repo = repoOf("acme/app");
  const id = prId(repo, 11);
  const cachedId = prId(repo, 12);
  const statusOf = (key: string) => ({
    list: "review",
    author: "alex",
    checks: "passing",
    review: "changes_requested",
    merge: "blocked",
    jaiReview: "changes_requested",
    jaiReviewedAt: "2026-11-06T05:00:00Z",
    requestedAt: "2026-11-06T08:00:00Z",
    reviewDueAt: "2026-11-07T08:00:00Z",
    draft: false,
    changeRequest: {
      requestedAt: "2026-11-06T05:00:00Z",
      reRequested: true,
      reRequestedAt: "2026-11-06T08:00:00Z",
      checkKey: key,
    },
  });
  await runInDurableObject(index, (_instance, state) => {
    state.storage.sql.exec(
      `INSERT INTO pull_requests (id, repo, number, title, head, revision, list, updated_at, version, detail_version, status, changed_at, diff_state, diff_tried_at)
       VALUES (?, 'acme/app', 11, 'Fix cache key', ?, ?, 'review', '2026-11-06T08:00:00Z', 'v1', 'dv1', ?, ?, 'ready', 0),
              (?, 'acme/app', 12, 'Cached verdict', ?, ?, 'review', '2026-11-06T07:59:00Z', 'v1', 'dv1', ?, ?, 'ready', 0)`,
      id,
      HEAD,
      `${HEAD}-main`,
      JSON.stringify(statusOf(CHECK_KEY)),
      Date.now(),
      cachedId,
      HEAD,
      `${HEAD}-main`,
      JSON.stringify(statusOf(OTHER_KEY)),
      Date.now(),
    );
  });

  // Pre-seed R2 for PR #12 so queueChangeRequestChecks hydrates it without invoking AI.
  const cachedKey = aiKey({
    kind: "change_request_check",
    repo,
    number: 12,
    head: HEAD,
    checkKey: OTHER_KEY,
    requestedChangesAt: "2026-11-06T05:00:00Z",
    reRequestedAt: "2026-11-06T08:00:00Z",
  });
  await env.DIFFS.put(
    cachedKey,
    JSON.stringify({
      verdict: "addressed",
      summary: "Hydrated from R2 cache.",
      items: [{ point: "Test retries", status: "open", note: "No test." }],
      checkedAt: "2026-11-06T08:01:00Z",
      head: HEAD,
      checkKey: OTHER_KEY,
      requestedChangesAt: "2026-11-06T05:00:00Z",
      reRequestedAt: "2026-11-06T08:00:00Z",
    }),
  );

  const enqueued: unknown[] = [];
  const subEnv: Env = {
    ...(env as unknown as Env),
    CLAUDE_CODE_OAUTH_TOKEN: "test-oauth-token",
    AGENT: {} as Env["AGENT"],
    AI_JOBS: {
      idFromName: (name: string) => name,
      get: () => ({
        enqueue: async (job: unknown) => {
          enqueued.push(job);
        },
      }),
    } as unknown as Env["AI_JOBS"],
  };

  const runQueue = () =>
    runInDurableObject(index, async (instance) => {
      await (
        instance as unknown as { queueChangeRequestChecks(e: Env): Promise<void> }
      ).queueChangeRequestChecks(subEnv);
    });

  // First pass: enqueues PR #11 once, hydrates PR #12 directly from R2.
  await runQueue();
  expect(enqueued.length).toBe(1);
  let listed = await index.rows();
  const pr11 = listed.prs.find((row) => row.number === 11);
  const pr12 = listed.prs.find((row) => row.number === 12);
  expect(pr11?.status?.changeRequest?.check).toEqual({ status: "checking" });
  expect(pr12?.status?.changeRequest?.check).toEqual({
    status: "ready",
    verdict: "not_addressed",
    pointCount: 1,
    summary: "Hydrated from R2 cache.",
    checkedAt: "2026-11-06T08:01:00Z",
  });

  // Immediate second pass: strictly deduplicated, zero new jobs.
  await runQueue();
  expect(enqueued.length).toBe(1);

  // Simulate PR #11 getting stuck past stale timeout -> one retry, then timed-out failure on next stale pass.
  await runInDurableObject(index, (_instance, state) => {
    state.storage.sql.exec(
      "UPDATE pull_requests SET change_request_tried_at = ? WHERE id = ?",
      Date.now() - 15 * 60_000,
      id,
    );
  });
  await runQueue();
  expect(enqueued.length).toBe(2);

  await runInDurableObject(index, (_instance, state) => {
    state.storage.sql.exec(
      "UPDATE pull_requests SET change_request_tried_at = ? WHERE id = ?",
      Date.now() - 15 * 60_000,
      id,
    );
  });
  await runQueue();
  expect(enqueued.length).toBe(2);
  listed = await index.rows();
  expect(listed.prs.find((row) => row.number === 11)?.status?.changeRequest?.check?.status).toBe(
    "failed",
  );
});

test("PrIndex clears stale v1 change-request verdicts on version upgrade so PRs re-check cleanly", async () => {
  const index = env.PR_INDEX.getByName("change-request-v2-upgrade");
  const repo = repoOf("acme/app");
  const id = prId(repo, 21);
  const status = {
    list: "review",
    author: "alex",
    checks: "passing",
    review: "changes_requested",
    merge: "blocked",
    jaiReview: "changes_requested",
    jaiReviewedAt: "2026-11-06T05:00:00Z",
    requestedAt: "2026-11-06T08:00:00Z",
    reviewDueAt: "2026-11-07T08:00:00Z",
    draft: false,
    changeRequest: {
      requestedAt: "2026-11-06T05:00:00Z",
      reRequested: true,
      reRequestedAt: "2026-11-06T08:00:00Z",
      checkKey: CHECK_KEY,
    },
  };
  // Seed a v1 cached `unclear` state and downgrade meta version to simulate pre-v2 storage.
  await runInDurableObject(index, (_instance, state) => {
    state.storage.sql.exec(
      `INSERT INTO pull_requests (id, repo, number, title, head, revision, list, updated_at, version, detail_version, status, changed_at, diff_state, diff_tried_at, change_request_key, change_request_state, change_request_tried_at, change_request_attempts)
       VALUES (?, 'acme/app', 21, 'Fix window check', ?, ?, 'review', '2026-11-06T08:00:00Z', 'v1', 'dv1', ?, ?, 'ready', 0, ?, ?, ?, 1)`,
      id,
      HEAD,
      `${HEAD}-main`,
      JSON.stringify(status),
      Date.now(),
      CHECK_KEY,
      JSON.stringify({
        status: "ready",
        verdict: "unclear",
        summary: "The truncated diff omitted the helper file.",
        checkedAt: "2026-11-06T08:01:00Z",
      }),
      Date.now(),
    );
    state.storage.sql.exec(
      "INSERT OR REPLACE INTO meta (key, value) VALUES ('change_request_check_version', 1)",
    );
  });

  // Verify the v1 row initially shows the old unclear check.
  let listed = await index.rows();
  expect(listed.prs[0]?.status?.changeRequest?.check?.verdict).toBe("unclear");

  // Re-construct PrIndex against the same SQLite storage (simulating deploy/eviction) -> v2 clears stale state.
  await runInDurableObject(index, async (_instance, state) => {
    const { PrIndex } = await import("../../../src/pr-index.ts");
    new PrIndex(state, env as unknown as Env);
  });

  listed = await index.rows();
  expect(listed.prs[0]?.status?.changeRequest?.check).toBeUndefined();
});
