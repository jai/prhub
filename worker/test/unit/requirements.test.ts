import assert from "node:assert/strict";
import { test } from "vitest";
import { KEY_LINES_SYSTEM, REQUIREMENTS_SYSTEM, summaryOf } from "../../src/ai.ts";
import { repoOf, type Sha } from "../../src/ids.ts";
import { runAiJob } from "../../src/ai-run.ts";
import type { Env } from "../../src/env.ts";
import type { AiJob } from "../../src/models.ts";
import { fakeAgent } from "../support/agent-container.ts";
import { stubFetch } from "../support/fake-fetch.ts";
import { memoryR2 } from "../support/memory-r2.ts";
import { pullRequestRest } from "../support/pr-node.ts";

const SUMMARY = {
  risk: "low" as const,
  riskWhy: "Small.",
  points: ["One"],
  bugs: [],
  slop: { isSlop: false, tells: [] },
  proof: { holds: true, evidence: "The change matches its description." },
  tests: { quality: "not_applicable" as const, evidence: "Config change only." },
};

test("one ticket: fits is a tick with no gaps, a mismatch keeps up to four gaps", () => {
  const one = { keys: ["CORE-12"], text: "CORE-12: Sync holidays" };
  assert.deepEqual(
    summaryOf({ ...SUMMARY, requirements: { fits: true, gaps: ["ignored"] } }, [], one)
      .requirements,
    { state: "fits", tickets: ["CORE-12"], gaps: [] },
  );
  const gaps = [" No dry run ", "", "B", "C", "D", "E"];
  assert.deepEqual(
    summaryOf({ ...SUMMARY, requirements: { fits: false, gaps } }, [], one).requirements,
    { state: "mismatch", tickets: ["CORE-12"], gaps: ["No dry run", "B", "C", "D"] },
  );
});

test("more than one ticket says so and is not checked; none, or no answer, says nothing", () => {
  const two = { keys: ["CORE-12", "ENG-3"], text: null };
  assert.deepEqual(summaryOf(SUMMARY, [], two).requirements, {
    state: "multiple",
    tickets: ["CORE-12", "ENG-3"],
    gaps: [],
  });
  assert.equal(summaryOf(SUMMARY, [], { keys: [], text: null }).requirements, undefined);
  assert.equal(summaryOf(SUMMARY, [], { keys: ["CORE-12"], text: "t" }).requirements, undefined);
});

test("AI slop keeps up to four tells; a description that isn't slop has none", () => {
  const none = { keys: [], text: null };
  const tells = [" Hype: 'seamless' ", "", "B", "C", "D", "E"];
  assert.deepEqual(summaryOf({ ...SUMMARY, slop: { isSlop: true, tells } }, [], none).slop, {
    isSlop: true,
    tells: ["Hype: 'seamless'", "B", "C", "D"],
  });
  assert.deepEqual(summaryOf({ ...SUMMARY, slop: { isSlop: false, tells } }, [], none).slop, {
    isSlop: false,
    tells: [],
  });
});

test("a model answer with severity, proof and tests reaches the summary; evidence is trimmed", () => {
  const none = { keys: [], text: null };
  const full = summaryOf(
    {
      ...SUMMARY,
      proof: { holds: false, evidence: " Retry count is three, not two. " },
      tests: { quality: "mirror" as const, evidence: " Tests assert the same logic. " },
    },
    [],
    none,
  );
  assert.deepEqual(full.proof, { holds: false, evidence: "Retry count is three, not two." });
  assert.deepEqual(full.tests, { quality: "mirror", evidence: "Tests assert the same logic." });
});

test("proof and tests are always present in a model answer and reach the summary", () => {
  const none = { keys: [], text: null };
  const full = summaryOf(SUMMARY, [], none);
  assert.deepEqual(full.proof, {
    holds: true,
    evidence: "The change matches its description.",
  });
  assert.deepEqual(full.tests, {
    quality: "not_applicable",
    evidence: "Config change only.",
  });
});

const HEAD = "c".repeat(40) as Sha;
/** GitHub with acme/app#7 on `branch`, and Linear holding `issues` by key. */
function world(
  branch: string,
  issues: Record<string, { title: string; description: string }>,
): void {
  stubFetch((asked) => {
    if (asked.url === "https://api.linear.app/graphql") {
      const data = Object.fromEntries(
        (asked.graphql?.fields ?? []).map((field) => {
          const key = String(field.args.id);
          return [field.alias, issues[key] ? { identifier: key, ...issues[key] } : null];
        }),
      );
      return Response.json({ data });
    }
    return pullRequestRest(asked, HEAD, branch) ?? new Response("not here", { status: 500 });
  });
}

type Sent = { system: string; prompt: string; schema: unknown };

/** The subscription's container, answering `requirements` when its schema asks for them. What it was sent is kept. */
function agent() {
  return fakeAgent<Sent>((body) => {
    const asksRequirements = JSON.stringify(body.schema).includes("requirements");
    const requirements = { fits: false, gaps: ["Skips Fridays"] };
    const summary = asksRequirements ? { ...SUMMARY, requirements } : SUMMARY;
    return {
      subtype: "success",
      output: { items: [], summary: { ...summary } },
      model: "claude-sonnet-5-5",
      tokens: { input: 1, output: 1 },
      costUsd: 0,
    };
  });
}

async function keyLinesFor(
  branch: string,
  issues: Record<string, { title: string; description: string }>,
) {
  const container = agent();
  world(branch, issues);
  const store = memoryR2();
  const job: AiJob = {
    kind: "key_lines",
    repo: repoOf("acme/app"),
    number: 7,
    head: HEAD,
    context: 0,
  };
  const env = {
    GITHUB_TOKEN: "t",
    LINEAR_API_KEY: "lin",
    CLAUDE_CODE_OAUTH_TOKEN: "oat",
    AGENT: container.binding,
  } as Env;
  await runAiJob(job, env, store as never);
  const stored = JSON.parse(store.puts[0].value) as {
    summary: { requirements?: unknown };
    error?: string;
  };
  assert.equal(stored.error, undefined);
  return { requirements: stored.summary.requirements, sent: container.sent };
}

test("a PR whose branch names one ticket is checked against it, the ticket in the prompt", async () => {
  const { requirements, sent } = await keyLinesFor("alex/core-12-sync", {
    "CORE-12": { title: "Sync holidays", description: "Every weekday, Fridays too." },
  });
  assert.deepEqual(requirements, {
    state: "mismatch",
    tickets: ["CORE-12"],
    gaps: ["Skips Fridays"],
  });
  assert.match(
    sent[0].prompt,
    /<ticket>\nCORE-12: Sync holidays\n\nEvery weekday, Fridays too.\n<\/ticket>/,
  );
  assert.equal(sent[0].system, `${KEY_LINES_SYSTEM}\n\n${REQUIREMENTS_SYSTEM}`);
  assert.match(sent[0].system, /requirements/);
});

test("a branch key Linear lacks is no ticket; two it has are multiple, with no ticket in the prompt", async () => {
  const none = await keyLinesFor("fix-12", {});
  assert.equal(none.requirements, undefined);
  assert.equal(none.sent[0].system, KEY_LINES_SYSTEM);
  assert.doesNotMatch(none.sent[0].prompt, /<ticket>/);
  assert.doesNotMatch(JSON.stringify(none.sent[0].schema), /requirements/);

  const two = await keyLinesFor("core-12/eng-3", {
    "CORE-12": { title: "A", description: "" },
    "ENG-3": { title: "B", description: "" },
  });
  assert.deepEqual(two.requirements, {
    state: "multiple",
    tickets: ["CORE-12", "ENG-3"],
    gaps: [],
  });
  assert.doesNotMatch(two.sent[0].prompt, /<ticket>/);
});

test("an unknown severity like 'critical' is dropped instead of failing the answer", async () => {
  const DIFF_WITH_LINE =
    "diff --git a/src/a.ts b/src/a.ts\nindex 1..2 100644\n--- a/src/a.ts\n+++ b/src/a.ts\n@@ -10,3 +10,3 @@ function a() {\n const one = 1;\n-const two = 2;\n+const two = 3;\n const three = 3;\n";
  const container = fakeAgent(() => ({
    subtype: "success",
    output: {
      items: [
        {
          path: "src/a.ts",
          line: 11,
          side: "RIGHT",
          kind: "risk",
          why: "test",
          severity: "critical",
          suggestedFix: "fix it",
        },
      ],
      summary: { ...SUMMARY },
    },
    model: "claude-sonnet-5-5",
    tokens: { input: 1, output: 1 },
    costUsd: 0,
  }));
  stubFetch((asked) => {
    if (asked.url === "https://api.linear.app/graphql") {
      return Response.json({ data: {} });
    }
    if ((asked.headers.get("Accept") ?? "").includes("diff")) {
      return new Response(DIFF_WITH_LINE);
    }
    return Response.json({
      title: "Test",
      body: "",
      head: { sha: HEAD, ref: "main" },
      base: { ref: "main" },
    });
  });
  const store = memoryR2();
  const job: AiJob = {
    kind: "key_lines",
    repo: repoOf("acme/app"),
    number: 7,
    head: HEAD,
    context: 0,
  };
  await runAiJob(
    job,
    {
      GITHUB_TOKEN: "t",
      CLAUDE_CODE_OAUTH_TOKEN: "oat",
      AGENT: container.binding,
    } as Env,
    store as never,
  );
  const stored = JSON.parse(store.puts[0].value) as {
    items: { severity: string }[];
    error?: string;
  };
  assert.equal(stored.error, undefined, "the answer did not fail");
  assert.equal(stored.items[0].severity, undefined, "'critical' is dropped");
});

test("a risk item with a blank fix loses it; a non-decision item loses alternative; decision 'None.' becomes 'none'", async () => {
  const DIFF_WITH_LINE =
    "diff --git a/src/a.ts b/src/a.ts\nindex 1..2 100644\n--- a/src/a.ts\n+++ b/src/a.ts\n@@ -10,3 +10,3 @@ function a() {\n const one = 1;\n-const two = 2;\n+const two = 3;\n const three = 3;\n";
  const container = fakeAgent(() => ({
    subtype: "success",
    output: {
      items: [
        {
          path: "src/a.ts",
          line: 11,
          side: "RIGHT",
          kind: "risk",
          why: "test",
          severity: "should_fix",
          suggestedFix: "  ",
          alternative: "x",
          alternativeWhy: "y",
        },
        {
          path: "src/a.ts",
          line: 12,
          side: "RIGHT",
          kind: "decision",
          why: "chose X",
          severity: "by_design",
          suggestedFix: "No action needed.",
          alternative: "None.",
          alternativeWhy: "Nothing simpler.",
        },
      ],
      summary: { ...SUMMARY },
    },
    model: "claude-sonnet-5-5",
    tokens: { input: 1, output: 1 },
    costUsd: 0,
  }));
  stubFetch((asked) => {
    if (asked.url === "https://api.linear.app/graphql") {
      return Response.json({ data: {} });
    }
    if ((asked.headers.get("Accept") ?? "").includes("diff")) {
      return new Response(DIFF_WITH_LINE);
    }
    return Response.json({
      title: "Test",
      body: "",
      head: { sha: HEAD, ref: "main" },
      base: { ref: "main" },
    });
  });
  const store = memoryR2();
  const job: AiJob = {
    kind: "key_lines",
    repo: repoOf("acme/app"),
    number: 7,
    head: HEAD,
    context: 0,
  };
  await runAiJob(
    job,
    {
      GITHUB_TOKEN: "t",
      CLAUDE_CODE_OAUTH_TOKEN: "oat",
      AGENT: container.binding,
    } as Env,
    store as never,
  );
  const stored = JSON.parse(store.puts[0].value) as {
    items: { suggestedFix?: string; alternative?: string; alternativeWhy?: string }[];
    error?: string;
  };
  assert.equal(stored.error, undefined, "the answer did not fail");
  const risk = stored.items[0];
  assert.equal(risk.suggestedFix, undefined, "blank fix is dropped on risk item");
  assert.equal(risk.alternative, undefined, "alternative is dropped on non-decision item");
  assert.equal(risk.alternativeWhy, undefined, "alternativeWhy is dropped on non-decision item");
  const decision = stored.items[1];
  assert.equal(decision.alternative, "none", "'None.' normalises to 'none' on a decision item");
});

test("an unknown tests.quality like 'partial' is dropped and the summary has no tests", async () => {
  const DIFF_WITH_LINE =
    "diff --git a/src/a.ts b/src/a.ts\nindex 1..2 100644\n--- a/src/a.ts\n+++ b/src/a.ts\n@@ -10,3 +10,3 @@ function a() {\n const one = 1;\n-const two = 2;\n+const two = 3;\n const three = 3;\n";
  const container = fakeAgent(() => ({
    subtype: "success",
    output: {
      items: [
        {
          path: "src/a.ts",
          line: 11,
          side: "RIGHT",
          kind: "risk",
          why: "test",
          severity: "nit",
          suggestedFix: "ok",
        },
      ],
      summary: {
        ...SUMMARY,
        tests: { quality: "partial", evidence: "Some." },
      },
    },
    model: "claude-sonnet-5-5",
    tokens: { input: 1, output: 1 },
    costUsd: 0,
  }));
  stubFetch((asked) => {
    if (asked.url === "https://api.linear.app/graphql") {
      return Response.json({ data: {} });
    }
    if ((asked.headers.get("Accept") ?? "").includes("diff")) {
      return new Response(DIFF_WITH_LINE);
    }
    return Response.json({
      title: "Test",
      body: "",
      head: { sha: HEAD, ref: "main" },
      base: { ref: "main" },
    });
  });
  const store = memoryR2();
  const job: AiJob = {
    kind: "key_lines",
    repo: repoOf("acme/app"),
    number: 7,
    head: HEAD,
    context: 0,
  };
  await runAiJob(
    job,
    {
      GITHUB_TOKEN: "t",
      CLAUDE_CODE_OAUTH_TOKEN: "oat",
      AGENT: container.binding,
    } as Env,
    store as never,
  );
  const stored = JSON.parse(store.puts[0].value) as {
    summary: { tests?: { quality: string } };
    error?: string;
  };
  assert.equal(stored.error, undefined, "the answer did not fail");
  assert.equal(stored.summary.tests, undefined, "tests is omitted when quality is unknown");
});
