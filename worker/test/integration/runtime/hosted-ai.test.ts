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
    expect(log.mock.calls).toEqual([]);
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
    expect(log.mock.calls).toEqual(
      [review, pending].map(() => [
        "approval_write",
        { user_id: userId, repo: "example/project", number: 7, status: 429 },
      ]),
    );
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
    expect(log.mock.calls).toEqual(
      [200, 403].map((status) => [
        "approval_write",
        { user_id: userId, repo: "acme/app", number: 7, status },
      ]),
    );
  } finally {
    vi.unstubAllGlobals();
    log.mockRestore();
  }
});

test("hosted app requests from an account without a key get setup guidance without enqueuing AI", async () => {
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
        repo: "example/project",
        number: 1,
        feature,
        code: "anthropic_key_required",
        error: "Add your Anthropic API key in Settings > AI.",
      },
    ]),
  );
});
