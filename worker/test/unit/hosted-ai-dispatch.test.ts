import { beforeEach, expect, test, vi } from "vitest";
import { generateKeyLines, generateRewrite } from "../../src/ai.ts";
import { ask } from "../../src/ask.ts";
import type { Env } from "../../src/env.ts";
import { userEnv } from "../../src/hosted.ts";
import { repoOf, shaOf } from "../../src/ids.ts";
import { BUILT_IN_DEFAULTS } from "../../src/models.ts";
import { env } from "../support/env.ts";

const calls = vi.hoisted(() => ({
  apiKey: vi.fn(),
  messages: vi.fn(),
  subscription: vi.fn(),
  subscriptionAsk: vi.fn(),
  createSession: vi.fn(),
  updateVault: vi.fn(),
  sendEvents: vi.fn(),
}));

vi.mock("@anthropic-ai/sdk", () => ({
  default: class {
    constructor({ apiKey }: { apiKey: string }) {
      calls.apiKey(apiKey);
    }

    beta = {
      messages: { parse: calls.messages },
      vaults: { credentials: { update: calls.updateVault } },
      sessions: { create: calls.createSession, events: { send: calls.sendEvents } },
    };
  },
}));

vi.mock("../../src/github.ts", async (importOriginal) => ({
  ...(await importOriginal<typeof import("../../src/github.ts")>()),
  getFromGitHub: async () => Response.json({ title: "Update a test", body: "Before" }),
  liveDiff: async () => ({ response: new Response(""), version: `${HEAD}-main` }),
}));

vi.mock("../../src/app-token.ts", async (importOriginal) => ({
  ...(await importOriginal<typeof import("../../src/app-token.ts")>()),
  askRepoToken: async () => "synthetic-installation-token",
}));

vi.mock("../../src/agent-container.ts", async (importOriginal) => ({
  ...(await importOriginal<typeof import("../../src/agent-container.ts")>()),
  runOnSubscription: calls.subscription,
}));

vi.mock("../../src/ask-subscription.ts", async (importOriginal) => ({
  ...(await importOriginal<typeof import("../../src/ask-subscription.ts")>()),
  askOnSubscription: calls.subscriptionAsk,
}));

const HEAD = shaOf("0123456789abcdef0123456789abcdef01234567");
const REPO = repoOf("example/project");
const OWN_KEY = "synthetic-personal-key";
const SHARED_TOKEN = "synthetic-subscription";
const SERVICE_ID = "1001";
const OTHER_ID = "1002";
const summary = {
  risk: "low",
  riskWhy: "Small change",
  points: [],
  bugs: [],
  slop: { isSlop: false, tells: [] },
  proof: { holds: true, evidence: "Matches the description." },
  tests: { quality: "not_applicable" as const, evidence: "No testable change." },
};

function hostedEnv(userId: string, ownKey: string | null, askReady = true): Env {
  const base = env({
    AI_ON_API_KEY: "on",
    SERVICE_USER_ID: SERVICE_ID,
    CLAUDE_CODE_OAUTH_TOKEN: SHARED_TOKEN,
    AGENT: {} as Env["AGENT"],
    GITHUB_APP_ID: "1",
    GITHUB_APP_PRIVATE_KEY: "synthetic-app-key",
    DIFFS: { get: async () => null, put: async () => undefined } as unknown as R2Bucket,
  });
  return userEnv(base, {
    userId,
    login: "octocat",
    token: "synthetic-user-token",
    ai: {
      anthropicKey: ownKey,
      ask: askReady
        ? { agent_id: "agent", environment_id: "env", vault_id: "vault", credential_id: "cred" }
        : null,
    },
  });
}

const keyLines = (env: Env) =>
  generateKeyLines(REPO, 1, HEAD, 100, BUILT_IN_DEFAULTS.key_lines, env);
const rewrite = (env: Env) => generateRewrite(REPO, 1, HEAD, BUILT_IN_DEFAULTS.rewrite, env);
const question = (env: Env) =>
  ask(REPO, 1, { head: HEAD, question: "What changed?", anchor: null }, BUILT_IN_DEFAULTS.ask, env);

beforeEach(() => {
  vi.resetAllMocks();
  const model = BUILT_IN_DEFAULTS.key_lines.model;
  calls.messages.mockResolvedValue({
    model,
    usage: { input_tokens: 1, output_tokens: 1 },
    stop_reason: "end_turn",
    parsed_output: { items: [], summary },
  });
  calls.createSession.mockResolvedValue({
    id: "session",
    resources: [{ type: "github_repository", id: "repo" }],
  });
});

test.each([OTHER_ID, SERVICE_ID])(
  "hosted user %s runs key lines, rewrite and Ask with their own key",
  async (userId) => {
    const person = hostedEnv(userId, OWN_KEY);
    await keyLines(person);
    calls.messages.mockResolvedValueOnce({
      model: BUILT_IN_DEFAULTS.rewrite.model,
      usage: { input_tokens: 1, output_tokens: 1 },
      stop_reason: "end_turn",
      parsed_output: { description: "After" },
    });
    await rewrite(person);
    await question(person);

    expect(calls.messages).toHaveBeenCalledTimes(2);
    expect(calls.createSession).toHaveBeenCalledOnce();
    expect(calls.sendEvents).toHaveBeenCalledOnce();
    expect(calls.apiKey).toHaveBeenCalled();
    for (const args of calls.apiKey.mock.calls) {
      expect(args).toEqual([OWN_KEY]);
    }
    expect(calls.subscription).not.toHaveBeenCalled();
    expect(calls.subscriptionAsk).not.toHaveBeenCalled();
  },
);

test("an unconfigured hosted user gets setup guidance without a model call", async () => {
  const person = hostedEnv(OTHER_ID, null);
  for (const run of [keyLines, rewrite, question]) {
    await expect(run(person)).rejects.toThrow("Add your Anthropic API key in Settings > AI.");
  }
  expect(calls.apiKey).not.toHaveBeenCalled();
  expect(calls.subscription).not.toHaveBeenCalled();
  expect(calls.subscriptionAsk).not.toHaveBeenCalled();
});

test("the service user's incomplete Managed Agents setup does not fall back to the subscription", async () => {
  await expect(question(hostedEnv(SERVICE_ID, OWN_KEY, false))).rejects.toThrow(
    "Save your Anthropic API key again in Settings > AI.",
  );
  expect(calls.apiKey).not.toHaveBeenCalled();
  expect(calls.subscriptionAsk).not.toHaveBeenCalled();
});

test("the configured service user without a key can dispatch all three features on the subscription", async () => {
  const person = hostedEnv(SERVICE_ID, null);
  const answer = {
    tokens: { input: 1, output: 1 },
    model: BUILT_IN_DEFAULTS.key_lines.model,
    costUsd: 0,
  };
  calls.subscription
    .mockResolvedValueOnce({ ...answer, output: { items: [], summary } })
    .mockResolvedValueOnce({ ...answer, output: { description: "After" } });
  await keyLines(person);
  await rewrite(person);
  await question(person);

  expect(calls.subscription).toHaveBeenCalledTimes(2);
  expect(calls.subscriptionAsk).toHaveBeenCalledOnce();
  for (const mock of [calls.subscription, calls.subscriptionAsk]) {
    for (const args of mock.mock.calls) {
      expect(args[4].CLAUDE_CODE_OAUTH_TOKEN).toBe(SHARED_TOKEN);
    }
  }
  expect(calls.apiKey).not.toHaveBeenCalled();
});
