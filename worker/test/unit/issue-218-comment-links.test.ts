// jai/prhub#218: a link to a PR's comment names it by GitHub's number (`#discussion_r…`, `#issuecomment-…`,
// `#pullrequestreview-…`), which a GraphQL node id does not carry. The detail sends that number as `databaseId` on each
// comment and review, so the app can find the comment a tapped link names and show it on the PR's page. The Worker
// reads it as `fullDatabaseId` (a BigInt string): `databaseId` is deprecated on reviews and review comments, and is
// 32-bit where GitHub's numbers are already past 2^31.
import assert from "node:assert/strict";
import { test } from "vitest";
import { readPullRequests } from "../../src/github.ts";
import { prId, repoOf } from "../../src/ids.ts";
import { prNode } from "../support/pr-node.ts";
import { env, gitHub } from "../support/read-token-responses.ts";

const REF = { id: prId(repoOf("acme/app"), 7), repo: repoOf("acme/app"), number: 7 };

/** The detail's `Fields` fragment, as the Worker sent it. */
function fieldsFragment(body: string | null): string {
  const query = (JSON.parse(body ?? "{}") as { query?: string }).query ?? "";
  return /fragment Fields on PullRequest \{[\s\S]*/.exec(query)?.[0] ?? "";
}

test("testIssue218DetailCarriesEachCommentsAndReviewsDatabaseId", async () => {
  const thread = {
    id: "PRRT_1",
    isResolved: false,
    isOutdated: false,
    path: "src/app.ts",
    line: 3,
    diffSide: "RIGHT",
    comments: {
      nodes: [
        {
          id: "PRRC_1",
          fullDatabaseId: "2718281828",
          author: { login: "sam", avatarUrl: null },
          body: "Rename this?",
          createdAt: "2026-11-06T04:00:00Z",
          state: "SUBMITTED",
        },
      ],
    },
  };
  const node = prNode({ reviewThreads: { nodes: [thread] } });
  const calls = gitHub(() => ({ data: { p0: { pullRequest: node } } }));
  const read = await readPullRequests(
    [REF],
    env({ GITHUB_READ_TOKEN: undefined }),
    new Set(),
    async () => new Map(),
  );

  const fields = fieldsFragment(
    calls.find((call) => call.graphql?.spreads.has("Fields"))?.body ?? null,
  );
  assert.match(
    fields,
    /comments\(first: 100\) \{ nodes \{ id fullDatabaseId /,
    "the PR's comments",
  );
  assert.match(fields, /reviews\(last: 50\) \{ nodes \{ id fullDatabaseId /, "its reviews");
  assert.match(
    fields,
    /comments\(first: 30\) \{ nodes \{ id fullDatabaseId /,
    "its threads' comments",
  );
  assert.doesNotMatch(fields, /\bdatabaseId\b/, "never the deprecated 32-bit field");

  // Each number past 2^31, as a JSON number the app decodes as an Int; GitHub's string is not passed on.
  const detail = read.get(REF.id)?.detail;
  assert.equal(detail?.comments.nodes[0]?.databaseId, 8068529292);
  assert.equal(detail?.reviews.nodes[0]?.databaseId, 6531929935);
  assert.equal(detail?.reviewThreads.nodes[0]?.comments.nodes[0]?.databaseId, 2718281828);
  assert.ok(!JSON.stringify(detail).includes("fullDatabaseId"));
});

test("testIssue218ADetailWithoutGitHubsNumberCarriesNone", async () => {
  const node = prNode();
  for (const comment of node.comments.nodes) {
    Object.assign(comment, { fullDatabaseId: null });
  }
  // GraphQL's list may hold null for a node the token can't read: it is left out, and the rest is read.
  Object.assign(node.comments, { nodes: [null, ...node.comments.nodes] });
  gitHub(() => ({ data: { p0: { pullRequest: node } } }));
  const read = await readPullRequests(
    [REF],
    env({ GITHUB_READ_TOKEN: undefined }),
    new Set(),
    async () => new Map(),
  );
  const comment = read.get(REF.id)?.detail.comments.nodes[0];
  assert.ok(comment, "the comment is still read");
  assert.equal("databaseId" in comment, false);
});
