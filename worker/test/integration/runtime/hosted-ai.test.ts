import { env } from "cloudflare:workers";
import { expect, test, vi } from "vitest";
import { NO_AI, type SessionInfo, type TokenAnswer } from "../../../src/account-core.ts";
import type { Env } from "../../../src/env.ts";
import worker from "../../../src/index.ts";
import { prNode } from "../../support/pr-node.ts";

function hostedFixture() {
  const userId = "1002";
  const login = "octocat";
  const session: SessionInfo = {
    userId,
    login,
    state: "signed_in",
    reason: null,
    hasAnthropicKey: false,
    createdAt: 0,
  };
  const token: TokenAnswer = {
    kind: "ok",
    userId,
    login,
    token: "synthetic-user-token",
    ai: NO_AI,
  };
  const getJob = vi.fn(() => {
    throw new Error("An account without a key must not enqueue an AI job.");
  });
  const getAgent = vi.fn(() => {
    throw new Error("An account without a key must not reach the subscription.");
  });
  const requestEnv: Env = {
    ...(env as unknown as Env),
    HOSTED: "on",
    GITHUB_APP_CLIENT_ID: "app",
    GITHUB_APP_CLIENT_SECRET: "synthetic-app-secret",
    TOKEN_ENCRYPTION_KEY: "synthetic-token-key",
    AI_ON_API_KEY: "on",
    SERVICE_USER_ID: "1001",
    CLAUDE_CODE_OAUTH_TOKEN: "synthetic-subscription",
    INSTALLATIONS: {} as Env["INSTALLATIONS"],
    USER_ACCOUNTS: {
      idFromName: (name: string) => name,
      get: () => ({ session: async () => session, accessToken: async () => token }),
    } as unknown as Env["USER_ACCOUNTS"],
    AI_JOBS: { get: getJob } as unknown as Env["AI_JOBS"],
    AGENT: { get: getAgent } as unknown as Env["AGENT"],
  };

  return { userId, requestEnv, getJob, getAgent };
}

test("issue213 approval diagnostics require an opt-in for this account on every request", async () => {
  const { userId, requestEnv } = hostedFixture();
  const log = vi.spyOn(console, "info").mockImplementation(() => {});
  requestEnv.LIMIT_WRITES_PER_MINUTE = "1";
  requestEnv.PR_INDEX = {
    idFromName: (name: string) => name,
    get: () => ({
      consumeLimits: async () => ({
        allowed: false,
        name: "writes_per_minute",
        retryAfterMs: 1000,
      }),
    }),
  } as unknown as Env["PR_INDEX"];
  const post = (route: string, body: unknown, consent?: string) =>
    worker.fetch(
      new Request(`https://worker.example/prs/example/project/7/${route}`, {
        method: "POST",
        headers: {
          authorization: `Bearer ${userId}.${"a".repeat(43)}`,
          ...(consent ? { "X-PRHub-Review-Diagnostics": consent } : {}),
        },
        body: JSON.stringify(body),
      }),
      requestEnv,
      {} as ExecutionContext,
    );
  try {
    for (const consent of [undefined, "1003"]) {
      expect((await post("approval-event", "open", consent)).status).toBe(404);
      const review = { kind: "review", event: "APPROVE", commit: "c", body: "" };
      expect((await post("write", review, consent)).status).toBe(429);
    }
    expect((await post("approval-event", "open", userId)).status).toBe(429);
    // Only the counts-only write_result (jai/prhub#109): no approval diagnostics without this account's consent.
    expect(log.mock.calls.map(([event]) => event)).toEqual(["write_result", "write_result"]);
  } finally {
    log.mockRestore();
  }
});

test("issue213 approval events use the authenticated account and accept only a step", async () => {
  const { userId, requestEnv } = hostedFixture();
  const log = vi.spyOn(console, "info").mockImplementation(() => {});
  const post = (body: unknown, signedIn = true) =>
    worker.fetch(
      new Request("https://worker.example/prs/example/project/7/approval-event", {
        method: "POST",
        headers: signedIn
          ? {
              authorization: `Bearer ${userId}.${"a".repeat(43)}`,
              "X-PRHub-Review-Diagnostics": userId,
            }
          : {},
        body: JSON.stringify(body),
      }),
      requestEnv,
      {} as ExecutionContext,
    );
  try {
    const steps = ["open", "dismiss", "submit", "success", "failure"];
    for (const step of steps) {
      expect((await post(step)).status).toBe(204);
    }
    expect((await post("submit", false)).status).toBe(401);
    expect((await post({ step: "submit", user_id: "other", body: "private note" })).status).toBe(
      400,
    );
    expect((await post("arbitrary text")).status).toBe(400);
    expect(log.mock.calls).toEqual(
      steps.map((step) => [
        "approval_event",
        { user_id: userId, repo: "example/project", number: 7, step },
      ]),
    );
  } finally {
    log.mockRestore();
  }
});

test("issue213 logs each approval response without the review or a client-supplied identity", async () => {
  const { userId, requestEnv } = hostedFixture();
  const log = vi.spyOn(console, "info").mockImplementation(() => {});
  const post = (body: unknown) =>
    worker.fetch(
      new Request("https://worker.example/prs/example/project/7/write", {
        method: "POST",
        headers: {
          authorization: `Bearer ${userId}.${"a".repeat(43)}`,
          "X-PRHub-Review-Diagnostics": userId,
        },
        body: JSON.stringify(body),
      }),
      requestEnv,
      {} as ExecutionContext,
    );
  // Refuse before the GitHub boundary, even if a test fails.
  requestEnv.LIMIT_WRITES_PER_MINUTE = "1";
  requestEnv.PR_INDEX = {
    idFromName: (name: string) => name,
    get: () => ({
      consumeLimits: async () => ({
        allowed: false,
        name: "writes_per_minute",
        retryAfterMs: 1000,
      }),
    }),
  } as unknown as Env["PR_INDEX"];
  try {
    const review = { kind: "review", event: "APPROVE", commit: "c", body: "private note" };
    expect((await post(review)).status).toBe(429);
    const pending = { kind: "pending_submit", event: "APPROVE", body: "private note" };
    expect((await post(pending)).status).toBe(429);
    expect((await post({ ...review, event: "COMMENT" })).status).toBe(429);
    const limited = (kind: string) => [
      "write_result",
      {
        kind,
        answer: "detail",
        status: 429,
        outcome: "answered",
        github_ms: null,
        reread_ms: null,
        total_ms: expect.any(Number),
      },
    ];
    const approval = [
      "approval_write",
      { user_id: userId, repo: "example/project", number: 7, status: 429 },
    ];
    expect(log.mock.calls).toEqual([
      approval,
      limited("review"),
      approval,
      limited("pending_submit"),
      limited("review"),
    ]);
  } finally {
    log.mockRestore();
  }
});

test("issue213 logs the response status for accepted and rejected approvals only with consent", async () => {
  const { userId, requestEnv } = hostedFixture();
  const log = vi.spyOn(console, "info").mockImplementation(() => {});
  const post = (enabled: boolean) =>
    worker.fetch(
      new Request("https://worker.example/prs/acme/app/7/write", {
        method: "POST",
        headers: {
          authorization: `Bearer ${userId}.${"a".repeat(43)}`,
          ...(enabled ? { "X-PRHub-Review-Diagnostics": userId } : {}),
        },
        body: JSON.stringify({
          kind: "review",
          event: "APPROVE",
          commit: "c",
          body: "private note",
        }),
      }),
      requestEnv,
      {} as ExecutionContext,
    );
  let refused = false;
  vi.stubGlobal("fetch", async (input: RequestInfo | URL) => {
    const url = String(input instanceof Request ? input.url : input);
    if (url.endsWith("/pulls/7/reviews")) {
      return refused
        ? Response.json({ message: "private refusal" }, { status: 403 })
        : Response.json({ id: 1 }, { status: 201 });
    }
    if (url.endsWith("/graphql")) {
      return Response.json({ data: { p0: { pullRequest: prNode() } } });
    }
    throw new Error("Unexpected fixture request");
  });
  try {
    expect((await post(true)).status).toBe(200);
    refused = true;
    expect((await post(true)).status).toBe(403);
    expect((await post(false)).status).toBe(403);
    expect(log.mock.calls.filter(([event]) => event === "approval_write")).toEqual(
      [200, 403].map((status) => [
        "approval_write",
        { user_id: userId, repo: "acme/app", number: 7, status },
      ]),
    );
    expect(log.mock.calls.map(([event]) => event)).toEqual([
      "approval_write",
      "write_result",
      "approval_write",
      "write_result",
      "write_result",
    ]);
  } finally {
    vi.unstubAllGlobals();
    log.mockRestore();
  }
});

/**
 * A write route fixture whose clock moves only at its fake GitHub, when each answer is given: 100 ms a review or
 * comment post, 300 ms a read. It records the PRs marked for their urgent full read; `index` replaces the PR index.
 */
function issue109Fixture(
  github: (url: string) => Response | Promise<Response>,
  index?: Env["PR_INDEX"],
) {
  const fixture = hostedFixture();
  const marks: unknown[][] = [];
  const namespace = index ?? fixture.requestEnv.PR_INDEX;
  fixture.requestEnv.PR_INDEX = {
    idFromName: (name: string) => namespace.idFromName(name),
    get: (...args: Parameters<Env["PR_INDEX"]["get"]>) => {
      const stub = namespace.get(...args);
      // An RPC stub's methods are called on the stub itself; only `mark` is recorded on its way through.
      return new Proxy(stub, {
        get: (target, key) =>
          key === "mark"
            ? (...markArgs: Parameters<typeof target.mark>) => {
                marks.push(markArgs);
                return target.mark(...markArgs);
              }
            : Reflect.get(target, key),
      });
    },
  } as unknown as Env["PR_INDEX"];
  const log = vi.spyOn(console, "info").mockImplementation(() => {});
  let now = Date.now();
  vi.spyOn(Date, "now").mockImplementation(() => now);
  vi.stubGlobal("fetch", async (input: RequestInfo | URL) => {
    const url = String(input instanceof Request ? input.url : input);
    // Other requests (the re-read's optional extras, refused by the fixture) take no time, so the split stays exact.
    try {
      return await github(url);
    } finally {
      now += url.endsWith("/graphql") ? 300 : /\/(reviews|comments)$/.test(url) ? 100 : 0;
    }
  });
  const background: Promise<unknown>[] = [];
  const context = {
    waitUntil: (work: Promise<unknown>) => background.push(work),
  } as unknown as ExecutionContext;
  const post = (body: unknown, answer?: string) =>
    worker.fetch(
      new Request("https://worker.example/prs/acme/app/7/write", {
        method: "POST",
        headers: {
          authorization: `Bearer ${fixture.userId}.${"a".repeat(43)}`,
          ...(answer ? { "X-PRHub-Answer": answer } : {}),
        },
        body: JSON.stringify(body),
      }),
      fixture.requestEnv,
      context,
    );
  const lines = (name: string) =>
    log.mock.calls.filter(([event]) => event === name).map(([, fields]) => fields);
  const results = () => lines("write_result");
  const readbacks = () => lines("write_readback");
  const done = () => {
    expect(JSON.stringify(log.mock.calls)).not.toMatch(/acme|app\/|private|APPROVE|1002|octocat/);
    vi.unstubAllGlobals();
    vi.restoreAllMocks();
  };
  /** Runs what the Worker left for after its answer (a confirmed write's read-back); how each went. */
  const settle = async () =>
    (await Promise.allSettled(background.splice(0))).map((result) => result.status);
  const waiting = () => background.length;
  return { post, results, readbacks, marks, done, settle, waiting };
}

const detailRead = () => Response.json({ data: { p0: { pullRequest: prNode() } } });

test("issue109 logs each write's kind, status and GitHub and re-read times, with no verdict, account or words", async () => {
  let refused = false;
  const { post, results, done } = issue109Fixture((url) => {
    if (url.endsWith("/pulls/7/reviews") || url.endsWith("/issues/7/comments")) {
      return refused
        ? Response.json({ message: "private refusal" }, { status: 403 })
        : Response.json({ id: 1 }, { status: 201 });
    }
    if (url.endsWith("/graphql")) {
      return detailRead();
    }
    throw new Error("Unexpected fixture request");
  });
  try {
    const approve = { kind: "review", event: "APPROVE", commit: "c", body: "private note" };
    expect((await post(approve)).status).toBe(200);
    expect((await post({ kind: "comment", body: "private comment" })).status).toBe(200);
    refused = true;
    expect((await post(approve)).status).toBe(403);
    expect((await post({ kind: "not_a_write", body: "private words" })).status).toBe(400);
    const answered = { outcome: "answered", github_ms: 100, reread_ms: 300, total_ms: 400 };
    expect(results()).toEqual([
      { kind: "review", answer: "detail", status: 200, ...answered },
      { kind: "comment", answer: "detail", status: 200, ...answered },
      {
        kind: "review",
        answer: "detail",
        status: 403,
        outcome: "answered",
        github_ms: 100,
        reread_ms: null,
        total_ms: 100,
      },
      {
        kind: "invalid",
        answer: "detail",
        status: 400,
        outcome: "answered",
        github_ms: null,
        reread_ms: null,
        total_ms: 0,
      },
    ]);
  } finally {
    done();
  }
});

test("issue109 a copy answered from its receipt logs no GitHub or re-read time", async () => {
  const { post, results, done } = issue109Fixture((url) => {
    if (url.endsWith("/issues/7/comments")) {
      return Response.json({ id: 1 }, { status: 201 });
    }
    if (url.endsWith("/graphql")) {
      return detailRead();
    }
    throw new Error("Unexpected fixture request");
  });
  try {
    const comment = { kind: "comment", body: "private comment", client_ref: "c-109" };
    expect((await post(comment)).status).toBe(200);
    expect((await post(comment)).status).toBe(200);
    expect(results()).toEqual([
      {
        kind: "comment",
        answer: "detail",
        status: 200,
        outcome: "answered",
        github_ms: 100,
        reread_ms: 300,
        total_ms: 400,
      },
      {
        kind: "comment",
        answer: "detail",
        status: 200,
        outcome: "answered",
        github_ms: null,
        reread_ms: null,
        total_ms: 300,
      },
    ]);
  } finally {
    done();
  }
});

test("issue109 a write that throws before or after GitHub takes it logs once, as 500, and still throws", async () => {
  let failing: "post" | "read" = "post";
  const { post, results, done } = issue109Fixture((url) => {
    if (url.endsWith("/pulls/7/reviews")) {
      if (failing === "post") {
        throw new Error("private network failure");
      }
      return Response.json({ id: 1 }, { status: 201 });
    }
    if (url.endsWith("/graphql") && failing === "read") {
      throw new Error("private network failure");
    }
    throw new Error("Unexpected fixture request");
  });
  try {
    const approve = { kind: "review", event: "APPROVE", commit: "c", body: "private note" };
    await expect(post(approve)).rejects.toThrow();
    failing = "read";
    await expect(post(approve)).rejects.toThrow();
    expect(results()).toEqual([
      {
        kind: "review",
        answer: "detail",
        status: 500,
        outcome: "threw",
        github_ms: 100,
        reread_ms: null,
        total_ms: 100,
      },
      {
        kind: "review",
        answer: "detail",
        status: 500,
        outcome: "threw",
        github_ms: 100,
        reread_ms: 300,
        total_ms: 400,
      },
    ]);
  } finally {
    done();
  }
});

test("issue109 a confirmed answer comes when GitHub takes the write, and the PR is read back after it", async () => {
  let release = () => {};
  const held = new Promise<void>((resolve) => {
    release = resolve;
  });
  let refused = false;
  const { post, results, readbacks, marks, done, settle, waiting } = issue109Fixture(
    async (url) => {
      if (url.endsWith("/pulls/7/reviews")) {
        return refused
          ? Response.json({ message: "private refusal" }, { status: 403 })
          : Response.json({ id: 1 }, { status: 201 });
      }
      if (url.endsWith("/graphql")) {
        await held;
        return detailRead();
      }
      throw new Error("Unexpected fixture request");
    },
  );
  try {
    const approve = { kind: "review", event: "APPROVE", commit: "c", body: "private note" };
    // The read is held until after the answer: the answer cannot have waited for it.
    const answered = await post(approve, "confirmed");
    expect(answered.status).toBe(200);
    expect(await answered.json()).toEqual({ confirmed: true });
    expect(waiting()).toBe(1);
    expect(readbacks()).toEqual([]);
    release();
    expect(await settle()).toEqual(["fulfilled"]);
    expect(readbacks()).toEqual([
      { kind: "review", status: 200, outcome: "answered", reread_ms: 300 },
    ]);
    // The fixture's PR is on no list, so a read-back that went well marks nothing, as before.
    expect(marks).toEqual([]);
    refused = true;
    const refusal = await post(approve, "confirmed");
    expect(refusal.status).toBe(403);
    expect(waiting()).toBe(0);
    expect(results()).toEqual([
      {
        kind: "review",
        answer: "confirmed",
        status: 200,
        outcome: "answered",
        github_ms: 100,
        reread_ms: null,
        total_ms: 100,
      },
      {
        kind: "review",
        answer: "confirmed",
        status: 403,
        outcome: "answered",
        github_ms: 100,
        reread_ms: null,
        total_ms: 100,
      },
    ]);
  } finally {
    done();
  }
});

test("issue109 a read-back that throws after a confirmed answer is logged and still marks the PR", async () => {
  const { post, results, readbacks, marks, done, settle } = issue109Fixture((url) => {
    if (url.endsWith("/pulls/7/reviews")) {
      return Response.json({ id: 1 }, { status: 201 });
    }
    if (url.endsWith("/graphql")) {
      throw new Error("private network failure");
    }
    throw new Error("Unexpected fixture request");
  });
  try {
    const approve = { kind: "review", event: "APPROVE", commit: "c", body: "private note" };
    const answered = await post(approve, "confirmed");
    expect(await answered.json()).toEqual({ confirmed: true });
    expect(await settle()).toEqual(["rejected"]);
    expect(results().map((line) => [line.answer, line.status, line.outcome])).toEqual([
      ["confirmed", 200, "answered"],
    ]);
    expect(readbacks()).toEqual([
      { kind: "review", status: 500, outcome: "threw", reread_ms: 300 },
    ]);
    expect(marks).toEqual([["acme/app", 7, true, true]]);
  } finally {
    done();
  }
});

test("issue109 a limit and a busy copy answer as before when the app asks for a confirmed answer", async () => {
  let claim: "go" | "busy" = "go";
  const index = {
    idFromName: (name: string) => name,
    get: () => ({
      claimWrite: async () => claim,
      finishWrite: async () => {},
      consumeLimits: async () => ({
        allowed: false,
        name: "writes_per_minute",
        retryAfterMs: 1000,
      }),
    }),
  } as unknown as Env["PR_INDEX"];
  const { post, results, readbacks, done, waiting } = issue109Fixture(() => {
    throw new Error("Neither may reach GitHub");
  }, index);
  try {
    const comment = { kind: "comment", body: "private comment", client_ref: "c-109-limits" };
    const limited = await post(comment, "confirmed");
    expect(limited.status).toBe(429);
    expect(await limited.json()).not.toHaveProperty("confirmed");
    claim = "busy";
    const busy = await post(comment, "confirmed");
    expect(busy.status).toBe(503);
    expect(busy.headers.get("Retry-After")).toBe("10");
    expect(waiting()).toBe(0);
    expect(readbacks()).toEqual([]);
    expect(results().map((line) => [line.answer, line.status, line.github_ms])).toEqual([
      ["confirmed", 429, null],
      ["confirmed", 503, null],
    ]);
  } finally {
    done();
  }
});

test("issue109 older apps and unknown answers still get the PR's detail, and a confirmed copy is not read again", async () => {
  let reads = 0;
  const { post, results, done, settle } = issue109Fixture((url) => {
    if (url.endsWith("/issues/7/comments")) {
      return Response.json({ id: 1 }, { status: 201 });
    }
    if (url.endsWith("/graphql")) {
      reads += 1;
      return detailRead();
    }
    throw new Error("Unexpected fixture request");
  });
  try {
    const detail = await post({ kind: "comment", body: "private comment" }, "everything");
    expect(detail.status).toBe(200);
    expect(await detail.json()).toMatchObject({ title: expect.any(String) });
    const comment = { kind: "comment", body: "private comment", client_ref: "c-109-confirmed" };
    expect(await (await post(comment, "confirmed")).json()).toEqual({ confirmed: true });
    await settle();
    expect(reads).toBe(2);
    expect(await (await post(comment, "confirmed")).json()).toEqual({ confirmed: true });
    await settle();
    expect(reads).toBe(2);
    // The same copy from an app that asks for no answer in particular gets the detail, read live.
    const replayed = await post(comment);
    expect(replayed.status).toBe(200);
    expect(await replayed.json()).toMatchObject({ title: expect.any(String) });
    expect(reads).toBe(3);
    expect(results().map((line) => [line.answer, line.github_ms, line.reread_ms])).toEqual([
      ["detail", 100, 300],
      ["confirmed", 100, null],
      ["confirmed", null, null],
      ["detail", null, null],
    ]);
  } finally {
    done();
  }
});

test("issue213 missing keys give setup guidance without logging the PR or enqueuing AI", async () => {
  const { userId, requestEnv, getJob, getAgent } = hostedFixture();
  const log = vi.spyOn(console, "warn").mockImplementation(() => {});
  for (const [feature, method] of [
    ["key-lines", "GET"],
    ["rewrite", "GET"],
    ["ask", "POST"],
  ]) {
    const request = new Request(`https://worker.example/prs/example/project/1/${feature}`, {
      method,
      headers: { authorization: `Bearer ${userId}.${"a".repeat(43)}` },
    });
    const result = await worker.fetch(request, requestEnv, {} as ExecutionContext);
    expect(result.status).toBe(404);
    expect(await result.json()).toEqual({
      code: "anthropic_key_required",
      error: "Add your Anthropic API key in Settings > AI.",
    });
  }
  expect(getJob).not.toHaveBeenCalled();
  expect(getAgent).not.toHaveBeenCalled();
  expect(log.mock.calls).toEqual(
    ["key_lines", "rewrite", "ask"].map((feature) => [
      "ai_problem",
      {
        feature,
        code: "anthropic_key_required",
      },
    ]),
  );
});
