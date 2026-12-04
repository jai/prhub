// A PR's reviewers: suggested collaborators/teams with edit permissions, and adding/removing requested reviewers.
import assert from "node:assert/strict";
import { test } from "vitest";
import { reviewersOf } from "../../src/github.ts";
import { repoOf } from "../../src/ids.ts";
import { reviewersRoute } from "../../src/pr-reviewers.ts";
import { parseWrite } from "../../src/write-input.ts";
import { actForAsk, actionWords, writeToGitHub } from "../../src/write.ts";
import { env as envOf } from "../support/env.ts";
import { type Asked, stubFetch } from "../support/fake-fetch.ts";
import { env } from "../support/read-token-responses.ts";

const REPO = repoOf("acme/app");
const API = "https://api.github.com";

const sent = (calls: Asked[]) =>
  calls.map((call) => [call.method, call.url.replace(API, ""), call.body]);

const refusalOf = async (response: Response | null) =>
  response ? [response.status, ((await response.json()) as { error: string }).error] : null;

// --- Validation ----------------------------------------------------------------------------------------------------

test("reviewer writes accept valid user logins and team slugs, stripping optional @", () => {
  assert.deepEqual(parseWrite({ kind: "reviewer_add", reviewer: "  @alice " }), {
    kind: "reviewer_add",
    reviewer: "alice",
    team: false,
  });
  assert.deepEqual(parseWrite({ kind: "reviewer_remove", reviewer: "bob-1" }), {
    kind: "reviewer_remove",
    reviewer: "bob-1",
    team: false,
  });
  assert.deepEqual(parseWrite({ kind: "reviewer_add", reviewer: "acme/core-team", team: true }), {
    kind: "reviewer_add",
    reviewer: "acme/core-team",
    team: true,
  });
  assert.deepEqual(parseWrite({ kind: "reviewer_remove", reviewer: "core_team", team: true }), {
    kind: "reviewer_remove",
    reviewer: "core_team",
    team: true,
  });
});

test("reviewer writes reject empty, malformed, or control-character values", () => {
  for (const kind of ["reviewer_add", "reviewer_remove"]) {
    for (const reviewer of ["", "   ", "@", "alice bob", "../etc", "alice\nbob", "-bad", null, 7]) {
      assert.equal(parseWrite({ kind, reviewer }), null, `${kind} ${JSON.stringify(reviewer)}`);
    }
    assert.equal(parseWrite({ kind, reviewer: "acme/core-team", team: false }), null);
    assert.equal(parseWrite({ kind }), null);
  }
});

// --- Adding & removing ---------------------------------------------------------------------------------------------

test("reviewer_add posts reviewers for users and team_reviewers (normalized slug) for teams", async () => {
  const calls = stubFetch(() => Response.json({ number: 7 }, { status: 201 }));
  assert.equal(
    await writeToGitHub(REPO, 7, { kind: "reviewer_add", reviewer: "@alice" }, env()),
    null,
  );
  assert.equal(
    await writeToGitHub(
      REPO,
      7,
      { kind: "reviewer_add", reviewer: "acme/core-team", team: true },
      env(),
    ),
    null,
  );
  assert.deepEqual(sent(calls), [
    [
      "POST",
      "/repos/acme/app/pulls/7/requested_reviewers",
      JSON.stringify({ reviewers: ["alice"] }),
    ],
    [
      "POST",
      "/repos/acme/app/pulls/7/requested_reviewers",
      JSON.stringify({ team_reviewers: ["core-team"] }),
    ],
  ]);
  assert.deepEqual(
    calls.map((call) => call.token),
    ["owner", "owner"],
  );
});

test("reviewer_remove deletes reviewers for users and team_reviewers for teams", async () => {
  const calls = stubFetch(() => Response.json({ number: 7 }, { status: 200 }));
  assert.equal(
    await writeToGitHub(REPO, 7, { kind: "reviewer_remove", reviewer: "bob" }, env()),
    null,
  );
  assert.equal(
    await writeToGitHub(
      REPO,
      7,
      { kind: "reviewer_remove", reviewer: "core-team", team: true },
      env(),
    ),
    null,
  );
  assert.deepEqual(sent(calls), [
    [
      "DELETE",
      "/repos/acme/app/pulls/7/requested_reviewers",
      JSON.stringify({ reviewers: ["bob"] }),
    ],
    [
      "DELETE",
      "/repos/acme/app/pulls/7/requested_reviewers",
      JSON.stringify({ team_reviewers: ["core-team"] }),
    ],
  ]);
});

test("GitHub's refusal of a reviewer change reaches the client in GitHub's words", async () => {
  stubFetch(() =>
    Response.json(
      { message: "Review cannot be requested from pull request author." },
      { status: 422 },
    ),
  );
  const refused = await writeToGitHub(REPO, 7, { kind: "reviewer_add", reviewer: "alice" }, env());
  assert.deepEqual(await refusalOf(refused), [
    422,
    "Review cannot be requested from pull request author.",
  ]);
});

test("Ask's github_act supports reviewer_add and reviewer_remove with plain words", async () => {
  stubFetch(() =>
    Response.json({ html_url: "https://github.com/acme/app/pull/7" }, { status: 200 }),
  );
  assert.equal(
    actionWords({ kind: "reviewer_add", reviewer: "@alice" }),
    "Requested review from alice",
  );
  assert.equal(
    actionWords({ kind: "reviewer_remove", reviewer: "bob" }),
    "Removed review request for bob",
  );
  assert.deepEqual(await actForAsk(REPO, 7, { kind: "reviewer_add", reviewer: "alice" }, env()), {
    error: null,
    url: "https://github.com/acme/app/pull/7",
  });
  assert.deepEqual(await actForAsk(REPO, 7, { kind: "reviewer_remove", reviewer: "bob" }, env()), {
    error: null,
    url: "https://github.com/acme/app/pull/7",
  });
});

// --- Suggestions endpoint ------------------------------------------------------------------------------------------

function gitHubForReviewers(options: {
  permission?: string | null;
  viewerDidAuthor?: boolean;
  author?: string | null;
  users?: { login: string; name?: string | null; avatarUrl?: string | null }[];
  recentReviewers?: string[];
  teams?: { slug: string; name: string }[] | number;
  missingPR?: boolean;
}): Asked[] {
  return stubFetch((asked) => {
    if (asked.graphql) {
      return Response.json({
        data: {
          repository: {
            viewerPermission: options.permission ?? "WRITE",
            assignableUsers: { nodes: options.users ?? [] },
            pullRequest: options.missingPR
              ? null
              : {
                  viewerDidAuthor: options.viewerDidAuthor ?? false,
                  author: options.author ? { login: options.author } : null,
                },
            recent: {
              nodes: (options.recentReviewers ?? []).map((login) => ({
                reviews: { nodes: [{ author: { login } }] },
              })),
            },
          },
        },
      });
    }
    if (typeof options.teams === "number") {
      return new Response(null, { status: options.teams });
    }
    return Response.json(options.teams ?? []);
  });
}

test("reviewersRoute ranks recent reviewers first, excludes PR author, appends sorted teams, and checks permissions", async () => {
  const calls = gitHubForReviewers({
    permission: "WRITE",
    author: "dan",
    users: [
      { login: "dan", name: "Dan Author", avatarUrl: null },
      { login: "carol", name: "Carol Chen", avatarUrl: "https://avatars.example/carol" },
      { login: "alice", name: "Alice Nguyen", avatarUrl: "https://avatars.example/alice" },
      { login: "bob", name: null, avatarUrl: null },
    ],
    recentReviewers: ["bob", "carol", "bob"],
    teams: [
      { slug: "web-team", name: "Web Team" },
      { slug: "core-team", name: "Core Team" },
    ],
  });

  const response = await reviewersRoute(REPO, 7, new URLSearchParams(), env());
  assert.equal(response.status, 200);
  assert.equal(response.headers.get("Cache-Control"), "no-store");
  assert.deepEqual(await response.json(), {
    reviewers: [
      { login: "bob", name: null, avatarUrl: null, team: false, recent: true },
      {
        login: "carol",
        name: "Carol Chen",
        avatarUrl: "https://avatars.example/carol",
        team: false,
        recent: true,
      },
      {
        login: "alice",
        name: "Alice Nguyen",
        avatarUrl: "https://avatars.example/alice",
        team: false,
        recent: false,
      },
      { login: "core-team", name: "Core Team", avatarUrl: null, team: true, recent: false },
      { login: "web-team", name: "Web Team", avatarUrl: null, team: true, recent: false },
    ],
    canEdit: true,
  });

  const gql = calls.find((call) => call.graphql);
  assert.equal(gql?.token, "owner", "viewerPermission and viewerDidAuthor go as the owner");
  assert.deepEqual(gql?.graphql?.variables, { owner: "acme", name: "app", number: 7, query: null });
});

test("reviewersRoute passes ?q= to GraphQL, filters teams, and tolerates 403 on /teams", async () => {
  const calls = gitHubForReviewers({
    permission: "READ",
    viewerDidAuthor: true,
    users: [{ login: "alice", name: "Alice Nguyen", avatarUrl: null }],
    teams: 403,
  });

  const response = await reviewersRoute(REPO, 7, new URLSearchParams("q=%40ali"), env());
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), {
    reviewers: [
      { login: "alice", name: "Alice Nguyen", avatarUrl: null, team: false, recent: false },
    ],
    canEdit: true,
  });
  const gql = calls.find((call) => call.graphql);
  assert.deepEqual(gql?.graphql?.variables, {
    owner: "acme",
    name: "app",
    number: 7,
    query: "ali",
  });
});

test("reviewersRoute sets canEdit false for read-only non-author and 404 when PR is missing", async () => {
  gitHubForReviewers({ permission: "READ", viewerDidAuthor: false, users: [] });
  const readOnly = (await (await reviewersRoute(REPO, 7, new URLSearchParams(), env())).json()) as {
    canEdit: boolean;
  };
  assert.equal(readOnly.canEdit, false);

  gitHubForReviewers({ missingPR: true });
  const missing = await reviewersRoute(REPO, 7, new URLSearchParams(), env());
  assert.equal(missing.status, 404);

  const hosted = envOf({ GITHUB_TOKEN: "ghu_alice", SIGNED_IN_USER_ID: "1001" });
  const hostedCalls = gitHubForReviewers({ users: [] });
  await reviewersRoute(REPO, 7, new URLSearchParams(), hosted);
  assert.deepEqual(
    hostedCalls.map((call) => call.token),
    ["ghu_alice", "ghu_alice"],
  );
});

// --- Detail reviewer teamSlug --------------------------------------------------------------------------------------

test("reviewersOf preserves teamSlug on team review requests without suppressing user reviews", () => {
  const reviewers = reviewersOf({
    reviewRequests: {
      nodes: [
        { requestedReviewer: { login: "alice", avatarUrl: "https://avatars.example/alice" } },
        {
          requestedReviewer: {
            name: "Core Team",
            slug: "core-team",
            avatarUrl: "https://avatars.example/core",
          },
        },
      ],
    },
    latestReviews: {
      nodes: [
        {
          author: { login: "bob", avatarUrl: "https://avatars.example/bob" },
          state: "APPROVED",
          submittedAt: null,
        },
      ],
    },
  });
  assert.deepEqual(reviewers, [
    { login: "bob", avatarUrl: "https://avatars.example/bob", state: "APPROVED" },
    { login: "alice", avatarUrl: "https://avatars.example/alice", state: "REQUESTED" },
    {
      login: "Core Team",
      avatarUrl: "https://avatars.example/core",
      state: "REQUESTED",
      teamSlug: "core-team",
    },
  ]);
});
