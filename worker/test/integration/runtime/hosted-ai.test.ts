import { env } from "cloudflare:workers";
import { expect, test, vi } from "vitest";
import { NO_AI, type SessionInfo, type TokenAnswer } from "../../../src/account-core.ts";
import type { Env } from "../../../src/env.ts";
import worker from "../../../src/index.ts";

test("hosted app requests from an account without a key get setup guidance without enqueuing AI", async () => {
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
  const log = vi.spyOn(console, "warn").mockImplementation(() => {});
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
