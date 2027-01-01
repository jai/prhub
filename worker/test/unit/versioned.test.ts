import assert from "node:assert/strict";
import { test, vi } from "vitest";
import { isRevisionOf, parseSha, repoOf, revisionOf, type Sha } from "../../src/ids.ts";
import { FAILURE_KEPT_MS, isStaleFailure, runAiJob } from "../../src/ai-run.ts";
import { runOnSubscription } from "../../src/agent-container.ts";
import { prDiff } from "../../src/ask-subscription.ts";
import type { Env } from "../../src/env.ts";
import { liveDiff, revisionFrom } from "../../src/github.ts";
import { type LiveRead, serveVersioned, storeDiff, VERSION_METADATA } from "../../src/versioned.ts";
import { fakeAgent } from "../support/agent-container.ts";
import { stubFetch } from "../support/fake-fetch.ts";
import { type MemoryR2, memoryR2 } from "../support/memory-r2.ts";
import { finnPrBody, pullRequestRest } from "../support/pr-node.ts";
import { type AiJob, aiKey } from "../../src/models.ts";

const OLD = "a".repeat(40) as Sha;
const NEW = "b".repeat(40) as Sha;
const OLD_REVISION = revisionOf(OLD, "main");
const NEW_REVISION = revisionOf(NEW, "main");
function live(body: string, version: string | null, status = 200): () => Promise<LiveRead> {
  return async () => ({ response: new Response(body, { status }), version });
}

/** `serveVersioned` with its deferred writes run before the test looks. */
async function serve(store: MemoryR2, requested: string, load: () => Promise<LiveRead>) {
  const pending: Promise<unknown>[] = [];
  const response = await serveVersioned(
    store as never,
    `k/${requested}`,
    requested,
    "text/plain",
    load,
    (promise) => pending.push(promise),
  );
  await Promise.all(pending);
  return { status: response.status, body: await response.text() };
}

/** GitHub with acme/app#7 at `head`; returns every request it was sent. */
const gitHubAt = (head: Sha) =>
  stubFetch((asked) => pullRequestRest(asked, head) ?? new Response("not here", { status: 500 }));

/** Each put with the revision it was kept under. */
const versionedPuts = (store: MemoryR2) =>
  store.puts.map(({ key, value, customMetadata }) => ({
    key,
    value,
    version: customMetadata?.[VERSION_METADATA],
  }));

test("a commit is 40 lowercase hex characters, and a revision is of its head", () => {
  assert.equal(parseSha(OLD), OLD);
  assert.equal(parseSha("A".repeat(40)), null);
  assert.equal(parseSha("a".repeat(39)), null);
  assert.equal(parseSha(42), null);
  assert.ok(isRevisionOf(OLD_REVISION, OLD));
  assert.ok(!isRevisionOf(OLD_REVISION, NEW));
});

test("a diff read after the head moved on is answered but not kept under the old revision", async () => {
  const store = memoryR2();
  const answer = await serve(store, OLD_REVISION, live("new diff", NEW_REVISION));
  assert.deepEqual(answer, { status: 200, body: "new diff" });
  assert.deepEqual(store.puts, []);
});

test("a live read of the revision asked for is kept under it, and answers from R2 after that", async () => {
  const store = memoryR2();
  await serve(store, OLD_REVISION, live("old diff", OLD_REVISION));
  assert.deepEqual(versionedPuts(store), [
    { key: `k/${OLD_REVISION}`, value: "old diff", version: OLD_REVISION },
  ]);
  const again = await serve(store, OLD_REVISION, () => assert.fail("R2 has it"));
  assert.equal(again.body, "old diff");
});

test("a read whose version can't be told, or that GitHub refused, is never kept", async () => {
  const store = memoryR2();
  assert.equal((await serve(store, OLD_REVISION, live("diff", null))).body, "diff");
  assert.equal((await serve(store, OLD_REVISION, live("gone", OLD_REVISION, 404))).status, 404);
  assert.deepEqual(store.puts, []);
});

test("the index marks a diff ready only from a copy known to be of the row's revision", async () => {
  const key = `k/${OLD_REVISION}`;
  const verified = memoryR2({
    [key]: { body: "old diff", customMetadata: { [VERSION_METADATA]: OLD_REVISION } },
  });
  assert.equal(
    await storeDiff(verified as never, key, OLD_REVISION, () => assert.fail("R2 has it")),
    "ready",
  );

  // A copy from before the check, read again: the head has moved, so it stays pending and nothing is written.
  const legacy = memoryR2({ [key]: { body: "new diff" } });
  assert.equal(
    await storeDiff(legacy as never, key, OLD_REVISION, live("new diff", NEW_REVISION)),
    "pending",
  );
  assert.deepEqual(legacy.puts, []);

  const fresh = memoryR2();
  assert.equal(
    await storeDiff(fresh as never, key, OLD_REVISION, live("old diff", OLD_REVISION)),
    "ready",
  );
  assert.deepEqual(versionedPuts(fresh), [{ key, value: "old diff", version: OLD_REVISION }]);
});

test("too large is said only of the row's own revision", async () => {
  const key = `k/${OLD_REVISION}`;
  assert.equal(
    await storeDiff(memoryR2() as never, key, OLD_REVISION, live("", OLD_REVISION, 406)),
    "too_large",
  );
  assert.equal(
    await storeDiff(memoryR2() as never, key, OLD_REVISION, live("", NEW_REVISION, 406)),
    "pending",
  );
});

test("a live diff says the revision GitHub is at once it has been read", async () => {
  gitHubAt(NEW);
  const read = await liveDiff("acme/app", 7, { GITHUB_TOKEN: "t" } as Env);
  assert.equal(read.version, NEW_REVISION);
  assert.equal(await read.response.text(), "diff --git a/x b/x\n");
  assert.equal(revisionFrom({ head: { sha: "nope" }, base: { ref: "main" } }), null);
});

test("a stored failure is shown for ten minutes, then the next ask makes the answer again", () => {
  const failed = JSON.stringify({ error: "Error: 400 credit balance is too low" });
  const storedAt = new Date("2026-11-11T06:00:00Z");
  assert.equal(isStaleFailure(failed, storedAt, storedAt.getTime() + FAILURE_KEPT_MS - 1), false);
  assert.equal(isStaleFailure(failed, storedAt, storedAt.getTime() + FAILURE_KEPT_MS), true);
  assert.equal(
    isStaleFailure(JSON.stringify({ items: [] }), storedAt, storedAt.getTime() + 86_400_000),
    false,
    "an answer is kept",
  );
});

test("a container that is not ready yet is asked again, and its last words are the failure", async () => {
  const answers = [
    new Response("There is no Container instance available at this time.", { status: 503 }),
    Response.json({ error: "Claude Code process exited with code 143" }, { status: 500 }),
    Response.json({
      subtype: "success",
      output: { items: [] },
      model: "m",
      tokens: { input: 1, output: 1 },
      costUsd: 0,
    }),
  ];
  let dropped = false;
  const agent = {
    idFromName: (name: string) => name,
    get: () => ({
      fetch: async () => {
        if (!dropped) {
          dropped = true;
          throw new Error("Network connection lost.");
        }
        return answers.shift()!;
      },
    }),
  };
  const env = { CLAUDE_CODE_OAUTH_TOKEN: "oat", AGENT: agent } as unknown as Env;
  const answer = await runOnSubscription(
    "s",
    "p",
    { type: "object" },
    { model: "m" as never, effort: "high" },
    env,
    async () => {},
  );
  assert.deepEqual(answer.output, { items: [] });
  assert.equal(dropped, true, "a dropped connection went again too");
  const log = vi.spyOn(console, "error").mockImplementation(() => {});
  for (const [message, kind] of [
    ["busy", "other"],
    ["There is no Container instance available at this time.", "no_instance"],
    ["Claude Code process exited with code 143", "exit_143"],
    ["Failed to verify port 8080 is available after 20000ms, last error: acme/app", "port_timeout"],
    ["exit code: 123456", "other"],
  ]) {
    const never = {
      idFromName: (name: string) => name,
      get: () => ({ fetch: async () => new Response(message) }),
    };
    await assert.rejects(
      runOnSubscription(
        "s",
        "p",
        {},
        { model: "m" as never, effort: "high" },
        { ...env, AGENT: never } as unknown as Env,
        async () => {},
      ),
      { message: `The AI container failed: ${message}` },
    );
    assert.deepEqual(log.mock.calls.at(-1), [
      "agent_container_failed",
      { kind, path: "/run", model: "m" },
    ]);
  }
});

test("Ask's diff is the PR's at the question's head, and none once the PR has moved past it", async () => {
  gitHubAt(NEW);
  assert.equal(
    await prDiff("acme/app" as never, 7, NEW, { GITHUB_TOKEN: "t" } as Env),
    "diff --git a/x b/x\n",
  );
  assert.equal(await prDiff("acme/app" as never, 7, OLD, { GITHUB_TOKEN: "t" } as Env), "");
});

const SUMMARY = {
  risk: "low",
  riskWhy: "Small and tested.",
  points: ["One", "Two", "Three", "Four", "Five", "Six"],
  bugs: [{ path: "x", line: 99, side: "RIGHT", why: "Off by one." }],
  slop: { isSlop: false, tells: ["ignored"] },
  proof: { holds: true, evidence: "The change matches its description." },
  tests: { quality: "real", evidence: "Tests cover the changed path." },
};

test("testIssue168KeyLinesReportsAnthropicBillingAndRedactsTheKey", async () => {
  const key = "fake-key-used-for-message-redaction";
  stubFetch(
    (asked) =>
      pullRequestRest(asked, NEW) ??
      Response.json(
        {
          error: {
            type: "invalid_request_error",
            message: `Your credit balance is too low: ${key}`,
          },
        },
        { status: 400 },
      ),
  );
  const log = vi.spyOn(console, "warn").mockImplementation(() => {});
  const store = memoryR2();
  const job: AiJob = {
    kind: "key_lines",
    repo: repoOf("acme/app"),
    number: 7,
    head: NEW,
    context: 0,
  };
  assert.equal(
    await runAiJob(
      job,
      { GITHUB_TOKEN: "t", AI_ON_API_KEY: "on", ANTHROPIC_API_KEY: key } as Env,
      store as never,
    ),
    false,
  );
  const failure = JSON.parse(store.puts[0].value) as { code: string; error: string };
  assert.equal(failure.code, "anthropic_billing");
  assert.match(failure.error, /credit.*add billing.*console\.anthropic\.com/i);
  assert.ok(
    log.mock.calls.some(([event, body]) => event === "ai_problem" && body.code === failure.code),
  );
  assert.doesNotMatch(JSON.stringify([failure, log.mock.calls]), new RegExp(key));
});

test("key lines for a head the PR has moved on from are never stored under that head", async () => {
  const toGitHub = gitHubAt(NEW);
  const others = () => toGitHub.filter((one) => !pullRequestRest(one, NEW));
  const store = memoryR2();
  const job: AiJob = {
    kind: "key_lines",
    repo: repoOf("acme/app"),
    number: 7,
    head: OLD,
    context: 3,
  };
  const ready = await runAiJob(
    job,
    { GITHUB_TOKEN: "t", ANTHROPIC_API_KEY: "k" } as Env,
    store as never,
  );
  assert.equal(ready, false);
  assert.equal(store.puts.length, 1);
  assert.equal(store.puts[0].key, aiKey(job));
  const stored = JSON.parse(store.puts[0].value) as Record<string, unknown>;
  assert.equal(stored.code, "pr_head_moved");
  assert.equal(stored.moved, true, "the app asks again at the newest commit");
  assert.match(String(stored.error), /moved on/);
  assert.deepEqual(others(), [], "no model was asked");
});

test("on the subscription, key lines come from the Agent SDK container, never the API", async () => {
  const toGitHub = gitHubAt(NEW);
  const others = () => toGitHub.filter((one) => !pullRequestRest(one, NEW));
  const { binding: agent, sent: asked } = fakeAgent(() => ({
    subtype: "success",
    output: { items: [], summary: SUMMARY },
    model: "claude-sonnet-5-5",
    tokens: { input: 10, output: 2 },
    costUsd: 0.0123,
  }));
  const store = memoryR2();
  const job: AiJob = {
    kind: "key_lines",
    repo: repoOf("acme/app"),
    number: 7,
    head: NEW,
    context: 0,
  };
  await runAiJob(
    job,
    {
      GITHUB_TOKEN: "t",
      ANTHROPIC_API_KEY: "k",
      CLAUDE_CODE_OAUTH_TOKEN: "oat",
      AGENT: agent,
    } as Env,
    store as never,
  );
  assert.equal(asked.length, 1);
  assert.equal(asked[0].model, "claude-sonnet-5-5");
  assert.equal((asked[0].schema as { type: string }).type, "object");
  assert.equal(
    "$schema" in (asked[0].schema as object),
    false,
    "Claude Code rejects a $schema it does not know",
  );
  const stored = JSON.parse(store.puts[0].value) as {
    items: unknown[];
    costCents: number;
    model: string;
  };
  assert.deepEqual(stored.items, []);
  assert.equal(stored.costCents, 1.23);
  const summary = (
    stored as unknown as {
      summary: { points: string[]; bugs: unknown[]; risk: string; slop: unknown };
    }
  ).summary;
  assert.equal(summary.risk, "low");
  assert.equal(summary.points.length, 5, "five points at most");
  assert.deepEqual(summary.bugs, [], "a bug at a line the diff doesn't show is dropped");
  assert.deepEqual(summary.slop, { isSlop: false, tells: [] }, "no tells when it isn't slop");
  assert.deepEqual(others(), [], "the API was never asked");
});

test("key lines ask about the author's words alone: the AI trace below them is never judged as slop", async () => {
  const body = finnPrBody("This PR makes holiday sync robust and seamless.");
  stubFetch(
    (asked) =>
      pullRequestRest(asked, NEW, "alex/retry", body) ?? new Response("not here", { status: 500 }),
  );
  const { binding: agent, sent: asked } = fakeAgent<{ prompt: string }>(() => ({
    subtype: "success",
    output: { items: [], summary: SUMMARY },
    model: "claude-sonnet-5-5",
    tokens: { input: 10, output: 2 },
    costUsd: 0.01,
  }));
  const job: AiJob = {
    kind: "key_lines",
    repo: repoOf("acme/app"),
    number: 7,
    head: NEW,
    context: 0,
  };
  await runAiJob(
    job,
    { GITHUB_TOKEN: "t", CLAUDE_CODE_OAUTH_TOKEN: "oat", AGENT: agent } as Env,
    memoryR2() as never,
  );
  assert.equal(asked.length, 1);
  const { prompt } = asked[0];
  assert.match(
    prompt,
    /<description>\n## Description\n\nThis PR makes holiday sync robust and seamless\./,
  );
  assert.doesNotMatch(prompt, /I have provided a clear description/, "no checklist");
  assert.doesNotMatch(
    prompt,
    /AI Assistance|Workflow trace|💬 Prompt|🛠️ Built|AGENTS\.repo\.md/,
    "no AI trace",
  );
});
