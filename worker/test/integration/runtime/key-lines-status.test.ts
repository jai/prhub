import { env, exports } from "cloudflare:workers";
import { createExecutionContext, runInDurableObject } from "cloudflare:test";
import { expect, test, vi } from "vitest";
import worker, { serveOwner } from "../../../src/index.ts";
import { FAILURE_KEPT_MS } from "../../../src/ai-run.ts";
import { prId, repoOf, shaOf } from "../../../src/ids.ts";
import { DEFAULT_CONTEXT } from "../../../src/key-lines.ts";
import { type AiJob, aiKey } from "../../../src/models.ts";
import { authorization } from "./values.ts";

const repo = repoOf("acme/app");
const head = shaOf("a".repeat(40));
const url = `https://prhub.test/prs/${repo}/7/key-lines-status?head=${head}`;
const answer = { items: [], context: DEFAULT_CONTEXT, leftOut: [] };

test("testIssue168OwnKeyIdleExplainsWhyAndOnlyAnExplicitRequestEnqueues", async () => {
  const configured = {
    ...env,
    AI_ON_API_KEY: "on",
    ANTHROPIC_API_KEY: "k",
    SIGNED_IN_USER_ID: "123",
  };
  const enqueue = vi.fn(async () => {});
  const isQueued = vi.fn(async () => false);
  configured.AI_JOBS = {
    idFromName: (name: string) => name,
    get: () => ({ isQueued, enqueue }),
  } as unknown as typeof env.AI_JOBS;
  const read = (path = url) =>
    serveOwner(new Request(path), configured, createExecutionContext(), true);
  const warnings = vi.spyOn(console, "warn").mockImplementation(() => {});
  const info = vi.spyOn(console, "info").mockImplementation(() => {});
  expect((await read()).status).toBe(204);
  expect(warnings).not.toHaveBeenCalled();
  expect(info).toHaveBeenCalledWith("key_lines_on_demand", { repo, number: 7 });
  expect((await read(`${url}&start=1`)).status).toBe(204);
  expect(enqueue).not.toHaveBeenCalled();
  expect((await read(url.replace("/key-lines-status", "/key-lines"))).status).toBe(202);
  expect(enqueue).toHaveBeenCalledOnce();
  expect(enqueue).toHaveBeenCalledWith(
    expect.objectContaining({ kind: "key_lines", repo, number: 7, head, context: DEFAULT_CONTEXT }),
    "123",
  );
  isQueued.mockResolvedValue(true);
  expect((await read()).status).toBe(202);
  expect(enqueue).toHaveBeenCalledOnce();

  const job: AiJob = { kind: "key_lines", repo, number: 7, head, context: DEFAULT_CONTEXT };
  await env.DIFFS.put(`users/123/${aiKey(job)}`, JSON.stringify(answer));
  const completed = await read();
  expect(await completed.json()).toEqual(answer);
  expect(enqueue).toHaveBeenCalledOnce();
});

test("testIssue168AskReadAndSendExplainWhySetupIsUnavailable", async () => {
  const configured = {
    ...env,
    AI_ON_API_KEY: "on",
    ANTHROPIC_API_KEY: "k",
    SIGNED_IN_USER_ID: "123",
    ASK_SETUP_CODE: "ask_managed_agents_denied",
  };
  const read = (method: string) =>
    serveOwner(
      new Request(`https://prhub.test/prs/${repo}/7/ask`, { method }),
      configured,
      createExecutionContext(),
      true,
    );
  const chat = await read("GET");
  expect(chat.status).toBe(200);
  expect(await chat.json()).toMatchObject({
    messages: [],
    isWorking: false,
    problem: expect.stringContaining("Ask your Anthropic admin"),
  });
  const send = await read("POST");
  expect(send.status).toBe(404);
  expect(await send.json()).toMatchObject({ code: "ask_managed_agents_denied" });
});

test("the read-only key lines status requires a bearer, GET and a valid head", async () => {
  expect((await exports.default.fetch(url)).status).toBe(401);
  expect(
    (await exports.default.fetch(url, { method: "POST", headers: authorization })).status,
  ).toBe(404);
  expect(
    (await exports.default.fetch(url.replace(head, "main"), { headers: authorization })).status,
  ).toBe(400);
});

test("key lines status follows an existing job and returns its result without starting or retrying it", async () => {
  const queue = env.AI_JOBS.getByName("runtime-test");
  const job: AiJob = { kind: "key_lines", repo, number: 7, head, context: DEFAULT_CONTEXT };
  const key = aiKey(job);
  // The runtime test blocks all external requests, and the route never uses the dummy key.
  const configured = { ...env, AI_ON_API_KEY: "on", ANTHROPIC_API_KEY: "k" };
  const read = () =>
    worker.fetch(
      new Request(`${url}&retry=1&context=0`, { headers: authorization }),
      configured,
      createExecutionContext(),
    );

  const idle = await read();
  expect(idle.status).toBe(204);
  expect(idle.headers.get("Cache-Control")).toBe("no-store");
  expect(await queue.isQueued(job)).toBe(false);

  // Seed the live queue without setting an alarm so the test never runs a model.
  await runInDurableObject(queue, (_, state) => {
    state.storage.sql.exec("INSERT INTO jobs (key, job) VALUES (?, ?)", key, JSON.stringify(job));
  });
  const active = await read();
  expect(active.status).toBe(202);
  expect(await active.json()).toEqual({ status: "working" });

  // The result becomes readable as soon as it is stored, including while the queue drains.
  await env.DIFFS.put(key, JSON.stringify(answer));
  const ready = await read();
  expect(ready.status).toBe(200);
  expect(await ready.json()).toEqual(answer);
  expect(await queue.isQueued(job)).toBe(true);

  const failure = { error: "Review generation failed." };
  await env.DIFFS.put(key, JSON.stringify(failure));
  await runInDurableObject(queue, (_, state) => {
    state.storage.sql.exec("DELETE FROM jobs WHERE key = ?", key);
  });
  const failed = await read();
  expect(failed.status).toBe(200);
  expect(await failed.json()).toEqual(failure);
  expect(await queue.isQueued(job)).toBe(false);
  expect(await (await env.DIFFS.get(key))?.json()).toEqual(failure);
});

test("unconfigured key lines preserve a stored answer and report that AI is unavailable otherwise", async () => {
  const job: AiJob = { kind: "key_lines", repo, number: 7, head, context: DEFAULT_CONTEXT };
  const queue = env.AI_JOBS.getByName("runtime-test");
  const key = aiKey(job);
  const read = () => exports.default.fetch(url, { headers: authorization });
  const unavailable = await read();
  expect(unavailable.status).toBe(412);
  expect(unavailable.headers.get("Cache-Control")).toBe("no-store");
  expect(await unavailable.json()).toMatchObject({
    code: "not_configured",
    error: expect.any(String),
  });
  expect(await queue.isQueued(job)).toBe(false);

  const failure = { error: "Earlier generation failed." };
  await env.DIFFS.put(key, JSON.stringify(failure));
  expect((await read()).status).toBe(412);
  expect(await (await env.DIFFS.get(key))?.json()).toEqual(failure);

  await env.DIFFS.put(key, JSON.stringify(answer));
  const ready = await read();
  expect(ready.status).toBe(200);
  expect(ready.headers.get("Cache-Control")).toBe("no-store");
  expect(await ready.json()).toEqual(answer);
});

test("an expired key setup failure neither masks queued review work nor starts a retry", async () => {
  const queue = env.AI_JOBS.getByName("runtime-test");
  const job: AiJob = { kind: "key_lines", repo, number: 7, head, context: DEFAULT_CONTEXT };
  const key = aiKey(job);
  const failure = { error: "Add your Anthropic API key in Settings > AI.", code: "not_configured" };
  const stored = await env.DIFFS.put(key, JSON.stringify(failure));
  if (stored === null) throw new Error("Expected the setup failure to be stored.");
  const configured = { ...env, AI_ON_API_KEY: "on", ANTHROPIC_API_KEY: "k" };
  const read = () =>
    worker.fetch(
      new Request(url, { headers: authorization }),
      configured,
      createExecutionContext(),
    );
  const clock = vi.spyOn(Date, "now").mockReturnValue(stored.uploaded.getTime() + FAILURE_KEPT_MS);
  try {
    expect((await read()).status).toBe(204);
    expect(await queue.isQueued(job)).toBe(false);

    await runInDurableObject(queue, (_, state) => {
      state.storage.sql.exec("INSERT INTO jobs (key, job) VALUES (?, ?)", key, JSON.stringify(job));
    });
    expect((await read()).status).toBe(202);
    expect(await queue.isQueued(job)).toBe(true);
    expect(await (await env.DIFFS.get(key))?.json()).toEqual(failure);
  } finally {
    clock.mockRestore();
  }
});

test("a PR row hints at background key lines only for a queued current head without a ready answer", async () => {
  const index = env.PR_INDEX.getByName("review-details-queued-hint");
  const id = prId(repo, 7);
  const previousHead = shaOf("b".repeat(40));
  await runInDurableObject(index, (_, state) => {
    state.storage.sql.exec(
      `INSERT INTO pull_requests (id, repo, number, title, head, revision, updated_at, diff_state, key_lines_queued)
       VALUES (?, ?, 7, 'Make retries clearer', ?, ?, '2026-12-01T00:00:00Z', 'ready', ?)`,
      id,
      repo,
      head,
      `${head}-main`,
      previousHead,
    );
  });
  const row = async () => (await index.rows()).prs[0];
  expect(await row()).not.toHaveProperty("keyLinesQueued");

  await runInDurableObject(index, (_, state) => {
    state.storage.sql.exec("UPDATE pull_requests SET key_lines_queued = ? WHERE id = ?", head, id);
  });
  expect(await row()).toMatchObject({ keyLines: null, keyLinesQueued: true });

  await index.keyLinesReady(id, head);
  const ready = await row();
  expect(ready?.keyLines).toBe(DEFAULT_CONTEXT);
  expect(ready).not.toHaveProperty("keyLinesQueued");
});
