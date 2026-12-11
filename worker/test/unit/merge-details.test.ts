import assert from "node:assert/strict";
import { test } from "vitest";
import { readChecks, readPullRequests } from "../../src/github.ts";
import { prId, repoOf } from "../../src/ids.ts";
import { prNode, readPr } from "../support/pr-node.ts";
import { env, gitHub } from "../support/read-token-responses.ts";

function check(name: string, state: string, isRequired = true) {
  return { __typename: "StatusContext", context: name, state, isRequired };
}

function rollup(nodes: ReturnType<typeof check>[], hasNextPage = false) {
  return { statusCheckRollup: { contexts: { nodes, pageInfo: { hasNextPage } } } };
}

test("the test merge result wins per check, and head-only checks still count", () => {
  const pr = readPr({
    commits: {
      nodes: [
        {
          commit: rollup([
            check("legacy-test", "SUCCESS"),
            check("head-pass", "SUCCESS"),
            check("head-fail", "FAILURE"),
          ]),
        },
      ],
    },
    potentialMergeCommit: rollup([
      check("legacy-test", "FAILURE"),
      check("optional", "FAILURE", false),
    ]),
    latestOpinionatedReviews: {
      nodes: [
        { author: { login: "reviewer-one" }, state: "CHANGES_REQUESTED" },
        { author: { login: "reviewer-two" }, state: "APPROVED" },
        null,
      ],
    },
    reviewDecision: "CHANGES_REQUESTED",
    isInMergeQueue: true,
    mergeBase: {
      refUpdateRule: {
        requiredStatusCheckContexts: ["legacy-test", "head-pass", "head-fail"],
        requiresSignatures: true,
      },
      rules: {
        nodes: [
          { type: "REQUIRED_LINEAR_HISTORY" },
          {
            type: "REQUIRED_STATUS_CHECKS",
            parameters: {
              strictRequiredStatusChecksPolicy: true,
              requiredStatusChecks: [{ context: "build" }],
            },
          },
          { type: "PULL_REQUEST", parameters: { requiredReviewThreadResolution: true } },
          { type: "CODE_SCANNING" },
        ],
      },
    },
  });
  assert.deepEqual(pr.detail.mergeDetails, {
    mergeable: "MERGEABLE",
    reviewDecision: "CHANGES_REQUESTED",
    checks: [
      { name: "head-fail", state: "failure" },
      { name: "legacy-test", state: "failure" },
      { name: "build", state: "missing" },
    ],
    queue: "queued",
    branchRules: ["signedCommits", "linearHistory", "upToDate", "resolvedConversations", "other"],
  });
  assert.deepEqual(pr.detail.changeRequesters, ["reviewer-one"]);
});

test("an incomplete rollup can confirm a reported wait without declaring other checks missing", () => {
  const pr = readPr({
    commits: { nodes: [{ commit: rollup([check("test", "EXPECTED")], true) }] },
    potentialMergeCommit: { statusCheckRollup: null },
    mergeBase: { refUpdateRule: { requiredStatusCheckContexts: ["test", "lint"] } },
  });
  assert.deepEqual(pr.detail.mergeDetails?.checks, [{ name: "test", state: "missing" }]);
});

test("branch protection can require conversation resolution and other merge rules", () => {
  const pr = readPr({
    mergeBase: {
      refUpdateRule: { requiresConversationResolution: true },
      branchProtectionRule: { requiresDeployments: true },
    },
  });
  assert.deepEqual(pr.detail.mergeDetails?.branchRules, ["resolvedConversations", "other"]);
});

test("an unmapped ruleset rule and a failing required status both stay visible", () => {
  const passingRun = {
    ...check("integration", "SUCCESS"),
    __typename: "CheckRun",
    status: "COMPLETED",
    conclusion: "SUCCESS",
  };
  const pr = readPr({
    commits: { nodes: [{ commit: rollup([check("integration", "FAILURE")]) }] },
    potentialMergeCommit: rollup([passingRun]),
    mergeBase: { rules: { nodes: [{ type: "CODE_QUALITY" }, { type: "NON_FAST_FORWARD" }] } },
  });
  assert.deepEqual(pr.detail.mergeDetails?.checks, [{ name: "integration", state: "failure" }]);
  assert.deepEqual(pr.detail.mergeDetails?.branchRules, ["other"]);
});

test("only forbidden optional merge fields are ignored on full and checks-only reads", async () => {
  const repo = repoOf("acme/app");
  const ref = { id: prId(repo, 7), repo, number: 7 };
  const account = env({ GITHUB_READ_TOKEN: undefined });
  const data = { p0: { pullRequest: prNode({ mergeBase: null }) } };
  let errors = [{ type: "FORBIDDEN", path: ["p0", "pullRequest", "mergeBase", "rules"] }];
  gitHub(() => ({ data, errors }));
  const full = () => readPullRequests([ref], account, new Set(), async () => new Map());
  const checks = async () => (await readChecks([ref], account)).get(ref.id);
  assert.deepEqual((await full()).get(ref.id)?.detail.mergeDetails?.branchRules, []);
  assert.equal(((await checks()) as { mergeStateStatus?: string })?.mergeStateStatus, "BLOCKED");

  for (const error of [
    { type: "FORBIDDEN", path: ["p0", "pullRequest", "reviewThreads"] },
    { type: "RATE_LIMITED", path: ["p0", "pullRequest", "mergeBase", "rules"] },
  ]) {
    errors = [error];
    await assert.rejects(full(), new RegExp(error.type));
    assert.equal(await checks(), "error");
  }
});
