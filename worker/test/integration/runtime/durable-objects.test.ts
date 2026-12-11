import { env, exports } from "cloudflare:workers";
import { evictDurableObject, runDurableObjectAlarm, runInDurableObject } from "cloudflare:test";
import { expect, test, vi } from "vitest";
import { NO_AI } from "../../../src/account-core.ts";
import type { Env } from "../../../src/env.ts";
import type { PendingSignIn } from "../../../src/hosted.ts";
import worker from "../../../src/index.ts";
import { LimitName, limitsOf, rateWindowOf } from "../../../src/limits.ts";
import { question } from "../../support/ask-queue-values.ts";
import { authorization } from "./values.ts";

test("the real PR index initializes its schema and keeps write receipts across eviction", async () => {
  const index = env.PR_INDEX.getByName("write-receipts");
  const now = Date.now();
  expect(await index.rows()).toEqual({ prs: [], synced_at: 0 });
  expect(await index.claimWrite("request-1", now)).toBe("go");
  expect(await index.claimWrite("request-1", now)).toBe("busy");
  await index.finishWrite("request-1", true, now);
  await evictDurableObject(index);
  expect(await index.claimWrite("request-1", now)).toBe("done");
  expect(await env.PR_INDEX.getByName("another-person").claimWrite("request-1", now)).toBe("go");
});

test("authenticated HTTP routes persist device events through the real PR index binding", async () => {
  const refused = await exports.default.fetch("https://prhub.test/device/event", {
    method: "POST",
    body: JSON.stringify({ kind: "runtime-test", marker: "must-not-land" }),
  });
  expect(refused.status).toBe(401);
  const accepted = await exports.default.fetch("https://prhub.test/device/event", {
    method: "POST",
    headers: authorization,
    body: JSON.stringify({ kind: "runtime-test", marker: "stored-through-route" }),
  });
  expect(accepted.status).toBe(204);
  await evictDurableObject(env.PR_INDEX.getByName("runtime-test"));
  const response = await exports.default.fetch("https://prhub.test/events", {
    headers: authorization,
  });
  expect(response.status).toBe(200);
  const events = await response.json<{ kind: string; detail: string }[]>();
  expect(
    events
      .filter((event) => event.kind === "runtime-test")
      .map((event) => JSON.parse(event.detail)),
  ).toEqual([{ marker: "stored-through-route" }]);
});

test("a sign-in survives eviction, is consumed once, and its expiry alarm removes it", async () => {
  const signIn = env.SIGN_INS!.getByName("pending-sign-in");
  const pending: PendingSignIn = {
    app_state: "app-state",
    app_challenge: "challenge",
    github_verifier: "verifier",
    redirect_uri: "https://prhub.test/auth/github/done",
    expires_at: Date.now() + 60_000,
  };
  await signIn.begin(pending);
  await evictDurableObject(signIn);
  expect(await signIn.take()).toEqual(pending);
  expect(await signIn.take()).toBeNull();
  expect(await runInDurableObject(signIn, (_, state) => state.storage.getAlarm())).toBeNull();
  await signIn.begin(pending);
  expect(await runInDurableObject(signIn, (_, state) => state.storage.getAlarm())).toBe(
    pending.expires_at,
  );
  expect(await runDurableObjectAlarm(signIn)).toBe(true);
  expect(await signIn.take()).toBeNull();
});

test("an IP limit's alarm clears expired storage and leaves the object able to count again", async () => {
  const limits = limitsOf({ LIMIT_PAIRING_ATTEMPTS_PER_IP_PER_HOUR: "1" });
  const window = rateWindowOf(limits, LimitName.PairingAttemptsPerIpPerHour);
  expect(window).not.toBeNull();
  const checks = [{ name: LimitName.PairingAttemptsPerIpPerHour, window: window! }];
  const counter = env.IP_LIMITS!.getByName("ip-limit");
  const now = Date.now();
  expect(await counter.consume(checks, "first", now)).toEqual({ allowed: true });
  expect((await counter.consume(checks, "second", now)).allowed).toBe(false);
  expect(await runInDurableObject(counter, (_, state) => state.storage.getAlarm())).toBe(
    now + window!.windowMs,
  );
  expect(await runDurableObjectAlarm(counter)).toBe(true);
  expect(
    await runInDurableObject(counter, (_, state) =>
      state.storage.sql.exec("SELECT * FROM limit_hits").toArray(),
    ),
  ).toEqual([]);
  expect(await counter.consume(checks, "after-expiry", now + window!.windowMs)).toEqual({
    allowed: true,
  });
});

test("a question queued in the real ask queue ends a held read's wait on its PR", async () => {
  const pr = "acme/api#7";
  const queue = env.AI_JOBS.get(env.AI_JOBS.idFromName("held-ask"));
  const { version, activity } = await queue.askNow(pr);
  expect(activity).toBeNull();
  const waited = queue.awaitAsk(pr, version, 30_000);
  await queue.queueAsk(question("held", "Is it tested?"), pr, null);
  await waited;
  expect((await queue.askNow(pr)).version).not.toBe(version);
  await runInDurableObject(queue, (_object, state) => state.storage.deleteAlarm());
});

test("hosted service delegation preserves the status and Feedback proxy for only its configured account", async () => {
  const accountNames: string[] = [];
  const indexNames: string[] = [];
  const queriedMerges: string[] = [];
  const feedbackCalls: Array<{ method: string; path: string; login: string | null; body: string }> =
    [];
  vi.stubGlobal("fetch", async (input: string, init: RequestInit) => {
    expect(input).toBe("https://api.github.com/graphql");
    expect(new Headers(init.headers).get("Authorization")).toBe("Bearer github-grant");
    const body = JSON.parse(String(init.body)) as { variables: { q: string } };
    queriedMerges.push(body.variables.q);
    return Response.json({ data: { search: { nodes: [] } } });
  });
  const hostedEnv: Env = {
    ...(env as unknown as Env),
    HOSTED: "on",
    GITHUB_APP_CLIENT_ID: "client-id",
    GITHUB_APP_CLIENT_SECRET: "client-secret",
    TOKEN_ENCRYPTION_KEY: "test-key",
    SERVICE_TOKEN: "service-grant",
    SERVICE_USER_ID: "4242",
    USER_ACCOUNTS: {
      idFromName: (name: string) => {
        accountNames.push(name);
        return name;
      },
      get: () => ({
        accessToken: async () => ({
          kind: "ok" as const,
          userId: "4242",
          login: "viewer",
          token: "github-grant",
          ai: NO_AI,
        }),
      }),
    } as unknown as Env["USER_ACCOUNTS"],
    INSTALLATIONS: {} as Env["INSTALLATIONS"],
    PR_INDEX: {
      idFromName: (name: string) => {
        indexNames.push(name);
        return name;
      },
      get: () => ({
        rows: async () => ({ prs: [], synced_at: 1 }),
        states: async (refs: string[]) => ({
          answer: {
            states: Object.fromEntries(refs.map((ref) => [ref, { state: "open" }])),
            unanswered: [],
          },
          githubCalls: 0,
        }),
      }),
    } as unknown as Env["PR_INDEX"],
    FEEDBACKKIT_APP: "sample-app",
    FEEDBACKKIT_TOKEN: "feedback-grant",
    FEEDBACKKIT: {
      async fetch(url: string, init: RequestInit) {
        const forwarded = new Request(url, init);
        expect(forwarded.headers.get("Authorization")).toBe("Bearer feedback-grant");
        expect(forwarded.headers.get("X-FeedbackKit-App")).toBe("sample-app");
        feedbackCalls.push({
          method: forwarded.method,
          path: new URL(forwarded.url).pathname,
          login: forwarded.headers.get("X-FeedbackKit-Login"),
          body: await forwarded.text(),
        });
        return Response.json({ forwarded: true });
      },
    } as unknown as Env["FEEDBACKKIT"],
  };
  const ctx = {
    waitUntil() {},
    passThroughOnException() {},
    props: {},
  } as unknown as ExecutionContext;

  function call(
    method: string,
    path: string,
    userId?: string,
    body?: string,
    token = "service-grant",
  ) {
    return worker.fetch(
      new Request(`https://prhub.test${path}`, {
        method,
        body,
        headers:
          userId === undefined ? {} : { "X-PRHub-Service-Token": token, "X-PRHub-User-Id": userId },
      }),
      hostedEnv,
      ctx,
    );
  }

  expect((await call("POST", "/prs/states")).status).toBe(404);
  expect((await call("POST", "/prs/states", "4242", undefined, "mismatch")).status).toBe(401);

  const status = [
    { method: "GET", path: "/prs", answer: { prs: [], synced_at: 1 } },
    { method: "GET", path: "/prs/merged", answer: { prs: [] } },
    { method: "GET", path: "/prs/merged?of=reviewed", answer: { prs: [] } },
    {
      method: "POST",
      path: "/prs/states",
      body: JSON.stringify({ refs: ["acme/api#7"] }),
      answer: { states: { "acme/api#7": { state: "open" } }, unanswered: [] },
    },
  ];
  const feedback = [
    { method: "GET", path: "/feedback" },
    { method: "GET", path: "/feedback/sample-chat" },
    { method: "POST", path: "/feedback", body: '{"text":"New chat"}' },
    { method: "POST", path: "/feedback/sample-chat", body: '{"text":"Follow-up"}' },
    { method: "PATCH", path: "/feedback/sample-chat", body: '{"title":"New title"}' },
  ];
  const routes = [
    ...status,
    ...feedback.map((route) => ({ ...route, answer: { forwarded: true } })),
  ];
  for (const { method, path, body, answer } of routes) {
    const denied = await call(method, path, "4343", body);
    expect(denied.status, `${method} ${path} for a different account`).toBe(403);
    const allowed = await call(method, path, "4242", body);
    expect(allowed.status, `${method} ${path} for the configured account`).toBe(200);
    expect(await allowed.json()).toEqual(answer);
  }
  expect((await call("POST", "/auth/signout", "4343")).status).toBe(403);
  expect((await call("GET", "/", "4343")).status).toBe(403);
  expect((await call("GET", "/", "4242")).status).toBe(200);
  expect((await call("POST", "/device/pair", "4242")).status).toBe(404);
  expect(accountNames).toEqual(routes.map(() => "user:4242"));
  expect(indexNames).toEqual(["user:4242", "user:4242"]);
  expect(queriedMerges).toEqual([
    expect.stringContaining("author:viewer"),
    expect.stringContaining("reviewed-by:viewer"),
  ]);
  expect(feedbackCalls).toEqual(
    feedback.map(({ method, path, body }) => ({
      method,
      path,
      body: body ?? "",
      login: "viewer",
    })),
  );
});

test("POST /prs/.../ask enforces allowed models and efforts and echoes the chosen pair", async () => {
  const head = "504754b2bc3ce5db892dde980e4bc83b60ff7a68";
  const askEnv = {
    ...env,
    AI_ON_API_KEY: "on",
    ANTHROPIC_API_KEY: "k",
    ASK_AGENT_ID: "a",
    ASK_ENVIRONMENT_ID: "e",
    ASK_VAULT_ID: "v",
    ASK_CREDENTIAL_ID: "c",
    AI_MODELS_ALLOWED: "claude-haiku-5-5,claude-sonnet-5-5",
    AI_EFFORT_MAX: "medium",
  } as unknown as Env;
  const ctx = {
    waitUntil() {},
    passThroughOnException() {},
    props: {},
  } as unknown as ExecutionContext;

  const badModel = await worker.fetch(
    new Request("https://prhub.test/prs/acme/api/7/ask", {
      method: "POST",
      headers: authorization,
      body: JSON.stringify({ question: "Why?", head, model: "claude-opus-5-5", effort: "low" }),
    }),
    askEnv,
    ctx,
  );
  expect(badModel.status).toBe(400);
  expect(await badModel.json()).toEqual({
    error: {
      code: "invalid_model_choice",
      message: "model must be one of claude-haiku-5-5, claude-sonnet-5-5",
    },
  });

  const badEffort = await worker.fetch(
    new Request("https://prhub.test/prs/acme/api/7/ask", {
      method: "POST",
      headers: authorization,
      body: JSON.stringify({ question: "Why?", head, model: "claude-sonnet-5-5", effort: "high" }),
    }),
    askEnv,
    ctx,
  );
  expect(badEffort.status).toBe(400);
  expect(await badEffort.json()).toEqual({
    error: {
      code: "invalid_model_choice",
      message: "effort must be one of low, medium for claude-sonnet-5-5",
    },
  });

  const ok = await worker.fetch(
    new Request("https://prhub.test/prs/acme/api/7/ask", {
      method: "POST",
      headers: authorization,
      body: JSON.stringify({
        question: "Is it tested?",
        head,
        model: "claude-sonnet-5-5",
        effort: "medium",
        client_ref: "model-choice-test-1",
      }),
    }),
    askEnv,
    ctx,
  );
  expect(ok.status).toBe(202);
  const chat = await ok.json<{ model: string | null; effort: string | null; isWorking: boolean }>();
  expect(chat.model).toBe("claude-sonnet-5-5");
  expect(chat.effort).toBe("medium");
  expect(chat.isWorking).toBe(true);
});
