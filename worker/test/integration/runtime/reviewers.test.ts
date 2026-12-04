// A PR's reviewers route, reviewer_add / reviewer_remove writes, and immediate PrIndex row update.
import { env, exports } from "cloudflare:workers";
import { expect, test, vi } from "vitest";
import { prNode } from "../../support/pr-node.ts";
import { authorization } from "./values.ts";

const REVIEWERS_URL = "https://prhub.test/prs/acme/app/7/reviewers";
const WRITE_URL = "https://prhub.test/prs/acme/app/7/write";

test("the reviewers route answers suggestions, respects ?q=, and counts GitHub calls", async () => {
  const asked: string[] = [];
  vi.stubGlobal("fetch", async (input: RequestInfo | URL) => {
    const url = String(input instanceof Request ? input.url : input);
    asked.push(url);
    if (url.endsWith("/graphql")) {
      return Response.json({
        data: {
          repository: {
            viewerPermission: "WRITE",
            assignableUsers: {
              nodes: [
                {
                  login: "alice",
                  name: "Alice Nguyen",
                  avatarUrl: "https://avatars.example/alice",
                },
                { login: "bob", name: "Bob Patel", avatarUrl: null },
              ],
            },
            pullRequest: { viewerDidAuthor: false, author: { login: "carol" } },
            recent: { nodes: [] },
          },
        },
      });
    }
    return Response.json([{ slug: "core-team", name: "Core Team" }]);
  });

  const response = await exports.default.fetch(`${REVIEWERS_URL}?q=ali`, {
    headers: authorization,
  });
  expect(response.status).toBe(200);
  expect(await response.json()).toEqual({
    reviewers: [
      {
        login: "alice",
        name: "Alice Nguyen",
        avatarUrl: "https://avatars.example/alice",
        team: false,
        recent: false,
      },
      { login: "bob", name: "Bob Patel", avatarUrl: null, team: false, recent: false },
    ],
    canEdit: true,
  });
  expect(response.headers.get("Server-Timing")).toBe('github;desc="github calls";dur=2');
  expect(asked.toSorted()).toEqual([
    "https://api.github.com/graphql",
    "https://api.github.com/repos/acme/app/teams?per_page=100",
  ]);
});

test("the reviewers route is behind the bearer, GET-only, and validates PR numbers", async () => {
  expect((await exports.default.fetch(REVIEWERS_URL)).status).toBe(401);
  const post = await exports.default.fetch(REVIEWERS_URL, {
    method: "POST",
    headers: authorization,
  });
  expect(post.status).toBe(404);
  for (const number of ["0", "2147483648"]) {
    const response = await exports.default.fetch(
      `https://prhub.test/prs/acme/app/${number}/reviewers`,
      { headers: authorization },
    );
    expect(response.status).toBe(404);
  }
});

test("removing yourself as a reviewer immediately updates or removes the PR in PrIndex rows without waiting for the alarm", async () => {
  const viewer = "runtime-test";
  let requestedReviewers: { login: string; avatarUrl: string }[] = [
    { login: viewer, avatarUrl: "https://avatars.example/viewer" },
    { login: "alice", avatarUrl: "https://avatars.example/alice" },
  ];
  let viewerReviewed = false;

  vi.stubGlobal("fetch", async (input: RequestInfo | URL, init?: RequestInit) => {
    const req = input instanceof Request ? input : new Request(input, init);
    const url = req.url;
    if (url.endsWith("/pulls/7/requested_reviewers") && req.method === "DELETE") {
      const payload = (await req.json()) as { reviewers?: string[] };
      const removed = new Set((payload.reviewers ?? []).map((login) => login.toLowerCase()));
      requestedReviewers = requestedReviewers.filter(
        (reviewer) => !removed.has(reviewer.login.toLowerCase()),
      );
      return Response.json({ number: 7 }, { status: 200 });
    }
    if (url.endsWith("/pulls/7/requested_reviewers") && req.method === "POST") {
      const payload = (await req.json()) as { reviewers?: string[] };
      for (const login of payload.reviewers ?? []) {
        if (!requestedReviewers.some((r) => r.login === login)) {
          requestedReviewers.push({ login, avatarUrl: `https://avatars.example/${login}` });
        }
      }
      return Response.json({ number: 7 }, { status: 201 });
    }
    if (url.endsWith("/graphql")) {
      const viewerReviews = viewerReviewed
        ? [
            {
              id: "r1",
              author: { login: viewer, avatarUrl: "https://avatars.example/viewer" },
              state: "COMMENTED",
              body: "Took a look",
              submittedAt: "2026-11-06T09:00:00Z",
            },
          ]
        : [];
      const node = prNode({
        number: 7,
        title: "Add reviewer controls",
        author: { __typename: "User", login: "carol", avatarUrl: "https://avatars.example/carol" },
        repository: { nameWithOwner: "acme/app", viewerDefaultMergeMethod: "SQUASH" },
        reviewRequests: {
          nodes: requestedReviewers.map((reviewer) => ({ requestedReviewer: reviewer })),
        },
        latestReviews: { nodes: viewerReviews },
        reviews: { nodes: viewerReviews },
      });
      return Response.json({ data: { p0: { pullRequest: node } } });
    }
    return new Response(null, { status: 404 });
  });

  // First add bob so PrIndex stores the row with viewer still on the review list.
  const added = await exports.default.fetch(WRITE_URL, {
    method: "POST",
    headers: { ...authorization, "Content-Type": "application/json" },
    body: JSON.stringify({ kind: "reviewer_add", reviewer: "bob" }),
  });
  expect(added.status).toBe(200);
  const addedDetail = (await added.json()) as { reviewers: { login: string; state: string }[] };
  expect(addedDetail.reviewers.map((r) => `${r.login}:${r.state}`)).toEqual([
    `${viewer}:REQUESTED`,
    "alice:REQUESTED",
    "bob:REQUESTED",
  ]);

  const rowsBefore = (await (
    await exports.default.fetch("https://prhub.test/prs", { headers: authorization })
  ).json()) as { prs: { repo: string; number: number; status: { list: string } | null }[] };
  expect(rowsBefore.prs).toHaveLength(1);
  expect(rowsBefore.prs[0]?.status?.list).toBe("review");

  // Remove viewer (no prior review): detail AND cached /prs list immediately drop the PR.
  const removed = await exports.default.fetch(WRITE_URL, {
    method: "POST",
    headers: { ...authorization, "Content-Type": "application/json" },
    body: JSON.stringify({ kind: "reviewer_remove", reviewer: viewer }),
  });
  expect(removed.status).toBe(200);
  const removedDetail = (await removed.json()) as { reviewers: { login: string; state: string }[] };
  expect(removedDetail.reviewers.map((r) => `${r.login}:${r.state}`)).toEqual([
    "alice:REQUESTED",
    "bob:REQUESTED",
  ]);

  const rowsAfterDrop = (await (
    await exports.default.fetch("https://prhub.test/prs", { headers: authorization })
  ).json()) as { prs: { repo: string; number: number }[] };
  expect(rowsAfterDrop.prs).toEqual([]);
  expect((await env.PR_INDEX.getByName("index").rows()).prs).toEqual([]);

  // Re-add viewer after they have submitted a review, then remove: row transitions immediately to `reviewed`.
  viewerReviewed = true;
  await exports.default.fetch(WRITE_URL, {
    method: "POST",
    headers: { ...authorization, "Content-Type": "application/json" },
    body: JSON.stringify({ kind: "reviewer_add", reviewer: viewer }),
  });
  const rowsRequested = (await (
    await exports.default.fetch("https://prhub.test/prs", { headers: authorization })
  ).json()) as { prs: { status: { list: string } | null }[] };
  expect(rowsRequested.prs[0]?.status?.list).toBe("review");

  await exports.default.fetch(WRITE_URL, {
    method: "POST",
    headers: { ...authorization, "Content-Type": "application/json" },
    body: JSON.stringify({ kind: "reviewer_remove", reviewer: viewer }),
  });
  const rowsReviewed = (await (
    await exports.default.fetch("https://prhub.test/prs", { headers: authorization })
  ).json()) as { prs: { status: { list: string } | null }[] };
  expect(rowsReviewed.prs).toHaveLength(1);
  expect(rowsReviewed.prs[0]?.status?.list).toBe("reviewed");
});
