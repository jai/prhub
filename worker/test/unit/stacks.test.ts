import assert from "node:assert/strict";
import { test } from "vitest";
import { parseStoredStack } from "../../src/boundary.ts";
import { readRepoOpenPullRequests, readsAsAnyone } from "../../src/github.ts";
import { repoOf } from "../../src/ids.ts";
import { resolveRepoStacks } from "../../src/stacks.ts";
import { stubFetch } from "../support/fake-fetch.ts";
import { env as readEnv } from "../support/read-token-responses.ts";

const REPO = repoOf("acme/web");

test("resolves a contiguous 4-PR stack in base-first order", () => {
  const stacks = resolveRepoStacks(
    REPO,
    [
      { number: 14, headRefName: "feat/step-4", baseRefName: "feat/step-3" },
      { number: 11, headRefName: "feat/step-1", baseRefName: "main" },
      { number: 13, headRefName: "feat/step-3", baseRefName: "feat/step-2" },
      { number: 12, headRefName: "feat/step-2", baseRefName: "feat/step-1" },
    ],
    "main",
  );

  assert.deepEqual(Object.fromEntries(stacks), {
    11: { id: "acme/web#11", position: 1, total: 4 },
    12: { id: "acme/web#11", position: 2, total: 4 },
    13: { id: "acme/web#11", position: 3, total: 4 },
    14: { id: "acme/web#11", position: 4, total: 4 },
  });
});

test("disjoint visible members (#2 and #4 of 4) share the exact same deterministic stack id and total", () => {
  const allOpen = [
    { number: 101, headRefName: "auth/1-schema", baseRefName: "main" },
    { number: 102, headRefName: "auth/2-service", baseRefName: "auth/1-schema" },
    { number: 103, headRefName: "auth/3-routes", baseRefName: "auth/2-service" },
    { number: 104, headRefName: "auth/4-ui", baseRefName: "auth/3-routes" },
  ];
  const stacks = resolveRepoStacks(REPO, allOpen, "main");
  const second = stacks.get(102);
  const fourth = stacks.get(104);

  assert.deepEqual(second, { id: "acme/web#101", position: 2, total: 4 });
  assert.deepEqual(fourth, { id: "acme/web#101", position: 4, total: 4 });
  assert.equal(second?.id, fourth?.id);
});

test("resolves branching and forked stacks with deterministic base-first ordering", () => {
  // #10 (base -> main) has two children: #11 (left -> base) -> #13 (left-2 -> left), and #12 (right -> base).
  const stacks = resolveRepoStacks(
    REPO,
    [
      { number: 13, headRefName: "feat/left-2", baseRefName: "feat/left" },
      { number: 12, headRefName: "feat/right", baseRefName: "feat/base" },
      { number: 10, headRefName: "feat/base", baseRefName: "main" },
      { number: 11, headRefName: "feat/left", baseRefName: "feat/base" },
    ],
    "main",
  );

  assert.deepEqual(Object.fromEntries(stacks), {
    10: { id: "acme/web#10", position: 1, total: 4 },
    11: { id: "acme/web#10", position: 2, total: 4 },
    13: { id: "acme/web#10", position: 3, total: 4 },
    12: { id: "acme/web#10", position: 4, total: 4 },
  });
  // Every parent strictly precedes its children.
  assert.ok(stacks.get(10)!.position < stacks.get(11)!.position);
  assert.ok(stacks.get(10)!.position < stacks.get(12)!.position);
  assert.ok(stacks.get(11)!.position < stacks.get(13)!.position);
});

test("ignores cycles, self-loops, and tails feeding into cycles without affecting other stacks", () => {
  const stacks = resolveRepoStacks(
    REPO,
    [
      // 2-cycle + tail feeding into the cycle
      { number: 20, headRefName: "cycle/a", baseRefName: "cycle/b" },
      { number: 21, headRefName: "cycle/b", baseRefName: "cycle/a" },
      { number: 22, headRefName: "cycle/tail", baseRefName: "cycle/a" },
      // 3-cycle
      { number: 30, headRefName: "tri/1", baseRefName: "tri/3" },
      { number: 31, headRefName: "tri/2", baseRefName: "tri/1" },
      { number: 32, headRefName: "tri/3", baseRefName: "tri/2" },
      // Self-loop
      { number: 40, headRefName: "self/a", baseRefName: "self/a" },
      // Valid 2-PR stack in the same repo
      { number: 50, headRefName: "valid/1", baseRefName: "main" },
      { number: 51, headRefName: "valid/2", baseRefName: "valid/1" },
    ],
    "main",
  );

  assert.deepEqual(Object.fromEntries(stacks), {
    50: { id: "acme/web#50", position: 1, total: 2 },
    51: { id: "acme/web#50", position: 2, total: 2 },
  });
});

test("ignores single non-stacked PRs, fork PRs as parents, and PRs whose head is the default branch", () => {
  const stacks = resolveRepoStacks(
    REPO,
    [
      // Standalone PRs targeting default branch and a release branch
      { number: 1, headRefName: "feat/solo", baseRefName: "main" },
      { number: 2, headRefName: "fix/release-solo", baseRefName: "release/v2" },
      { number: 3, headRefName: "fix/release-other", baseRefName: "release/v2" },
      // Fork PR whose head branch happens to be named `main` or `feat/x`
      { number: 4, headRefName: "main", baseRefName: "main", isCrossRepository: true },
      { number: 5, headRefName: "feat/forked", baseRefName: "main", isCrossRepository: true },
      // Same-repo PR targeting a branch named `feat/forked` should NOT attach to fork PR #5
      { number: 6, headRefName: "feat/child", baseRefName: "feat/forked" },
    ],
    "main",
  );

  assert.equal(stacks.size, 0);
});

test("parseStoredStack accepts valid metadata and rejects invalid or malformed payloads", () => {
  assert.deepEqual(parseStoredStack(JSON.stringify({ id: "acme/web#1", position: 2, total: 4 })), {
    id: "acme/web#1",
    position: 2,
    total: 4,
  });
  assert.equal(parseStoredStack(null), null);
  assert.equal(parseStoredStack("not-json"), null);
  assert.equal(parseStoredStack(JSON.stringify({ id: "", position: 1, total: 2 })), null);
  assert.equal(parseStoredStack(JSON.stringify({ id: "acme/web#1", position: 1, total: 1 })), null);
  assert.equal(parseStoredStack(JSON.stringify({ id: "acme/web#1", position: 5, total: 4 })), null);
  assert.equal(parseStoredStack(JSON.stringify({ id: "acme/web#1", position: 0, total: 4 })), null);
});

test("readRepoOpenPullRequests paginates, tolerates per-repo errors, and uses the read token", async () => {
  const seenTokens: string[] = [];
  let calls = 0;
  stubFetch((asked) => {
    assert.equal(asked.url, "https://api.github.com/graphql");
    assert.equal(
      readsAsAnyone("/graphql", { method: asked.method, body: asked.body ?? undefined }),
      true,
    );
    seenTokens.push(asked.token);
    calls += 1;
    if (calls === 1) {
      return Response.json({
        data: {
          r0: {
            defaultBranchRef: { name: "main" },
            pullRequests: {
              pageInfo: { hasNextPage: true, endCursor: "cursor-1" },
              nodes: [
                { number: 1, headRefName: "s/1", baseRefName: "main", isCrossRepository: false },
              ],
            },
          },
          r1: null,
        },
        errors: [{ type: "FORBIDDEN", path: ["r1"], message: "SAML required" }],
      });
    }
    return Response.json({
      data: {
        repository: {
          pullRequests: {
            pageInfo: { hasNextPage: false, endCursor: null },
            nodes: [
              { number: 2, headRefName: "s/2", baseRefName: "s/1", isCrossRepository: false },
            ],
          },
        },
      },
    });
  });

  const result = await readRepoOpenPullRequests(
    [repoOf("acme/web"), repoOf("acme/locked")],
    readEnv(),
  );
  assert.equal(result.size, 1);
  assert.deepEqual(result.get(repoOf("acme/web")), {
    defaultBranch: "main",
    pullRequests: [
      { number: 1, headRefName: "s/1", baseRefName: "main", isCrossRepository: false },
      { number: 2, headRefName: "s/2", baseRefName: "s/1", isCrossRepository: false },
    ],
  });
  assert.deepEqual(seenTokens, ["reader", "reader"]);
});
