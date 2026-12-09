import assert from "node:assert/strict";
import { test } from "vitest";
import { alertsFor } from "../../src/alerts.ts";
import type { Env } from "../../src/env.ts";
import { listOf, PROBE_BATCH_SIZE, probeListings, reviewActivityOf } from "../../src/github.ts";
import { prId, repoOf } from "../../src/ids.ts";
import { stateOf } from "../../src/pr-states.ts";
import { isBotOwnedByViewer } from "../../src/requester.ts";
import {
  ASSIGNED_SEED_PRS_MAX,
  lookUpTickets,
  parseAssignedTicketSeed,
} from "../../src/tickets.ts";
import { stubFetch } from "../support/fake-fetch.ts";

const OWNER = "alex";
const REVIEW_FROM_OWNER = {
  nodes: [{ author: { login: OWNER }, state: "APPROVED", submittedAt: "2026-11-01T01:00:00Z" }],
};

test("listOf exhaustively classifies every combination of state, draft, author, review, and ticket ownership", () => {
  const states = ["OPEN", "CLOSED", "MERGED"] as const;
  const drafts = [false, true] as const;
  const authors = [
    { kind: "owner" as const, node: { __typename: "User", login: OWNER } },
    { kind: "github-bot" as const, node: { __typename: "Bot", login: "dep-bot" } },
    { kind: "other-user" as const, node: { __typename: "User", login: "build-bot" } },
  ];
  const flags = [false, true] as const;

  let checked = 0;
  for (const state of states) {
    for (const isDraft of drafts) {
      for (const author of authors) {
        for (const reviewRequested of flags) {
          for (const wasAskedReviewed of flags) {
            for (const ownedViaTicket of flags) {
              for (const seededFromAssignedTicket of flags) {
                checked += 1;
                const got = listOf(
                  {
                    state,
                    isDraft,
                    author: author.node,
                    reviewRequests: {
                      nodes: reviewRequested ? [{ requestedReviewer: { login: OWNER } }] : [],
                    },
                    latestReviews: wasAskedReviewed ? REVIEW_FROM_OWNER : { nodes: [] },
                  },
                  OWNER,
                  wasAskedReviewed,
                  { ownedViaTicket, seededFromAssignedTicket },
                );

                let expected: "review" | "mine" | "reviewed" | null = null;
                if (state === "OPEN") {
                  if (isDraft) {
                    if (ownedViaTicket || (author.kind === "owner" && seededFromAssignedTicket)) {
                      expected = "mine";
                    }
                  } else if (author.kind !== "github-bot" || ownedViaTicket) {
                    if (reviewRequested) {
                      expected = "review";
                    } else if (author.kind === "owner" || ownedViaTicket) {
                      expected = "mine";
                    } else if (wasAskedReviewed) {
                      expected = "reviewed";
                    }
                  }
                }

                assert.equal(
                  got,
                  expected,
                  `state=${state} draft=${isDraft} author=${author.kind} req=${reviewRequested} reviewed=${wasAskedReviewed} owned=${ownedViaTicket} seeded=${seededFromAssignedTicket}`,
                );
              }
            }
          }
        }
      }
    }
  }
  assert.equal(checked, 3 * 2 * 3 * 2 * 2 * 2 * 2);
});

test("isBotOwnedByViewer matches login or Linear assignee name case-insensitively and rejects non-bots", () => {
  assert.equal(
    isBotOwnedByViewer(
      {
        authorIsBot: true,
        requestedBy: { login: null, name: "Alex Doe", avatarUrl: null, source: "linear" },
      },
      OWNER,
      "  alex doe ",
    ),
    true,
  );
  assert.equal(
    isBotOwnedByViewer(
      {
        authorIsBot: true,
        requestedBy: { login: "Alex", name: null, avatarUrl: null, source: "body" },
      },
      OWNER,
      null,
    ),
    true,
  );
  assert.equal(
    isBotOwnedByViewer(
      {
        authorIsBot: true,
        requestedBy: { login: null, name: "Sam Roe", avatarUrl: null, source: "linear" },
      },
      OWNER,
      "Alex Doe",
    ),
    false,
  );
  assert.equal(
    isBotOwnedByViewer(
      {
        authorIsBot: false,
        requestedBy: { login: OWNER, name: "Alex Doe", avatarUrl: null, source: "linear" },
      },
      OWNER,
      "Alex Doe",
    ),
    false,
  );
});

test("parseAssignedTicketSeed filters closed/merged attachments, merges duplicate PR refs across tickets, and enforces the cap", () => {
  const closedNumbers = [11, 12, 13, 14, 15, 16];
  const seed = parseAssignedTicketSeed({
    viewer: {
      name: "Alex Doe",
      assignedIssues: {
        nodes: [
          {
            identifier: "OPS-101",
            attachments: {
              nodes: [
                ...closedNumbers.map((number) => ({
                  url: `https://github.com/acme/infra/pull/${number}`,
                  metadata: { status: "closed", closedAt: "2026-06-01T08:00:00Z", mergedAt: null },
                })),
                {
                  url: "https://github.com/acme/infra/pull/20",
                  metadata: { status: "draft", draft: true, closedAt: null, mergedAt: null },
                },
                {
                  url: "https://github.com/acme/infra/pull/10",
                  metadata: { status: "merged", mergedAt: "2026-11-29T10:00:00Z" },
                },
                {
                  url: "https://docs.example/design",
                  metadata: null,
                },
              ],
            },
          },
          {
            identifier: "OPS-102",
            attachments: {
              nodes: [
                {
                  url: "https://github.com/Acme/Infra/pull/20",
                  metadata: null,
                },
                {
                  url: "https://github.com/acme/edge/pull/30",
                  metadata: { status: "open", closedAt: null, mergedAt: null },
                },
              ],
            },
          },
        ],
      },
    },
  });

  assert.deepEqual(seed, {
    viewerName: "Alex Doe",
    pullRequests: [
      {
        id: prId(repoOf("acme/infra"), 20),
        repo: repoOf("acme/infra"),
        number: 20,
        ticketKeys: ["OPS-101", "OPS-102"],
      },
      {
        id: prId(repoOf("acme/edge"), 30),
        repo: repoOf("acme/edge"),
        number: 30,
        ticketKeys: ["OPS-102"],
      },
    ],
  });

  const manyAttachments = Array.from({ length: ASSIGNED_SEED_PRS_MAX + 25 }, (_, index) => ({
    url: `https://github.com/acme/app/pull/${index + 1}`,
    metadata: { status: "open" },
  }));
  const capped = parseAssignedTicketSeed({
    viewer: {
      name: "Alex Doe",
      assignedIssues: {
        nodes: [{ identifier: "OPS-200", attachments: { nodes: manyAttachments } }],
      },
    },
  });
  assert.equal(capped?.pullRequests.length, ASSIGNED_SEED_PRS_MAX);
});

test("probeListings batches GitHub GraphQL probes, returns open drafts and non-drafts, and flags closed/merged/missing refs", async () => {
  const repo = repoOf("acme/infra");
  const refs = Array.from({ length: PROBE_BATCH_SIZE + 2 }, (_, index) => ({
    id: prId(repo, index + 1),
    repo,
    number: index + 1,
  }));
  const asked = stubFetch((request) => {
    assert.equal(request.url, "https://api.github.com/graphql");
    const fields = request.graphql?.fields ?? [];
    const data: Record<string, { pullRequest: unknown } | null> = {};
    const errors: { type: string; path: string[] }[] = [];
    for (const field of fields) {
      const pullField = field.fields[0];
      const num = Number(pullField?.args.number ?? 0);
      if (num === 1) {
        data[field.alias] = {
          pullRequest: {
            number: 1,
            state: "OPEN",
            isDraft: true,
            updatedAt: "2026-06-02T10:00:00Z",
            repository: { nameWithOwner: "acme/infra" },
            commits: { nodes: [{ commit: { statusCheckRollup: { state: "PENDING" } } }] },
          },
        };
      } else if (num === 2) {
        data[field.alias] = {
          pullRequest: {
            number: 2,
            state: "CLOSED",
            isDraft: true,
            updatedAt: "2026-06-01T08:00:00Z",
            repository: { nameWithOwner: "acme/infra" },
            commits: { nodes: [] },
          },
        };
      } else if (num === 3) {
        data[field.alias] = null;
        errors.push({ type: "NOT_FOUND", path: [field.alias] });
      } else if (num === 4) {
        data[field.alias] = null;
        errors.push({ type: "FORBIDDEN", path: [field.alias] });
      } else {
        data[field.alias] = {
          pullRequest: {
            number: num,
            state: "OPEN",
            isDraft: false,
            updatedAt: "2026-06-02T10:15:00Z",
            repository: { nameWithOwner: "acme/infra" },
            commits: { nodes: [{ commit: { statusCheckRollup: { state: "SUCCESS" } } }] },
          },
        };
      }
    }
    return Response.json(errors.length > 0 ? { data, errors } : { data });
  });

  const env = { GITHUB_TOKEN: "ghp_test", GITHUB_LOGIN: OWNER } as Env;
  const probed = await probeListings(
    [...refs, { id: prId(repoOf("Acme/Infra"), 1), repo: repoOf("Acme/Infra"), number: 1 }],
    env,
  );

  assert.equal(asked.length, 2, "27 unique refs batch into 25 + 2 GraphQL calls");
  assert.equal(probed.open.get(prId(repo, 1))?.isDraft, true);
  assert.equal(probed.open.get(prId(repo, 1))?.version, "2026-06-02T10:00:00Z.PENDING");
  assert.equal(probed.open.get(prId(repo, 5))?.isDraft, false);
  assert.equal(probed.open.has(prId(repo, 2)), false);
  assert.equal(probed.open.has(prId(repo, 3)), false);
  assert.equal(probed.open.has(prId(repo, 4)), false);
  assert.equal(probed.closed.has(prId(repo, 2)), true, "closed PR is marked closed");
  assert.equal(probed.closed.has(prId(repo, 3)), true, "NOT_FOUND PR is marked closed");
  assert.equal(
    probed.closed.has(prId(repo, 4)),
    false,
    "FORBIDDEN/SAML error is skipped without marking PR closed",
  );
});

test("lookUpTickets recovers valid tickets when a missing placeholder causes Linear data:null", async () => {
  let calls = 0;
  stubFetch((request) => {
    calls += 1;
    const body = JSON.parse(request.body ?? "{}") as { query?: string };
    const query = body.query ?? "";
    const pairs = [...query.matchAll(/(t\d+):\s*issue\(id:\s*"([^"]+)"\)/g)];
    const missing = pairs.filter(([, , key]) => key.startsWith("PLACEHOLDER-"));
    if (missing.length > 0) {
      return Response.json({
        data: null,
        errors: missing.map(([, alias]) => ({
          message: "Entity not found: Issue",
          path: [alias],
        })),
      });
    }
    const data: Record<string, unknown> = {};
    for (const [, alias, key] of pairs) {
      data[alias!] = {
        identifier: key,
        title: `Ticket ${key}`,
        url: `https://linear.app/acme/issue/${key}`,
        state: { name: "In Progress", type: "started", color: "#f2c94c" },
        assignee: { name: "Alex Doe", avatarUrl: null },
        delegate: { name: "AutoBot", avatarUrl: null },
        labels: { nodes: [] },
      };
    }
    return Response.json({ data });
  });

  const env = { LINEAR_API_KEY: "lin_test" } as Env;
  const tickets = await lookUpTickets(
    ["OPS-101", "PLACEHOLDER-1", "OPS-102", "PLACEHOLDER-2"],
    env,
  );
  assert.equal(calls, 2);
  assert.equal(tickets.get("OPS-101")?.found, true);
  assert.equal(tickets.get("OPS-101")?.assignee, "Alex Doe");
  assert.equal(tickets.get("OPS-102")?.found, true);
  assert.equal(tickets.get("PLACEHOLDER-1")?.found, false);
  assert.equal(tickets.get("PLACEHOLDER-2")?.found, false);
});

test("alertsFor suppresses approved and changes_requested pushes for draft PRs on list=mine", () => {
  const kinds = new Set(["review_requested", "approved", "changes_requested"] as const);
  const now = Date.parse("2026-06-02T12:00:00Z");
  const repo = repoOf("acme/infra");
  const base = {
    repo,
    number: 20,
    head: "a".repeat(40),
    title: "feat: Draft change [OPS-101]",
    list: "mine" as const,
    requestedAt: null,
  };

  assert.deepEqual(
    alertsFor(
      { list: "mine", review: "required" },
      { ...base, review: "approved", draft: true },
      kinds,
      now,
    ),
    [],
  );
  assert.deepEqual(
    alertsFor(
      { list: "mine", review: "required" },
      { ...base, review: "changes_requested", draft: true },
      kinds,
      now,
    ),
    [],
  );
  assert.equal(
    alertsFor(
      { list: "mine", review: "required" },
      { ...base, review: "approved", draft: false },
      kinds,
      now,
    ).length,
    1,
  );
  assert.equal(
    alertsFor(
      { list: "mine", review: "required" },
      { ...base, review: "changes_requested", draft: false },
      kinds,
      now,
    ).length,
    1,
  );
});

test("reviewActivityOf and stateOf report updated_at, latest_review_at, and approvals_on_head", () => {
  const oldSha = "1".repeat(40);
  const headSha = "2".repeat(40);
  const activity = reviewActivityOf({
    headRefOid: headSha,
    latestReviews: {
      nodes: [
        {
          author: { login: "sam" },
          state: "APPROVED",
          submittedAt: "2026-06-01T08:00:00Z",
          commit: { oid: oldSha },
        },
        {
          author: { login: "pat" },
          state: "APPROVED",
          submittedAt: "2026-06-02T09:00:00Z",
          commit: { oid: headSha },
        },
        {
          author: { login: "lee" },
          state: "CHANGES_REQUESTED",
          submittedAt: "2026-06-02T09:30:00Z",
          commit: { oid: headSha },
        },
      ],
    },
    reviews: {
      nodes: [{ submittedAt: "2026-06-02T10:00:00Z" }],
    },
  });
  assert.equal(activity.approvalsOnHead, 1);
  assert.equal(activity.latestReviewAt, "2026-06-02T10:00:00Z");

  const state = stateOf(
    {
      title: "Draft with stale approval",
      baseRefName: "main",
      state: "OPEN",
      isDraft: true,
      mergeable: "MERGEABLE",
      mergeStateStatus: "BEHIND",
      reviewDecision: null,
      createdAt: "2026-06-01T07:00:00Z",
      updatedAt: "2026-06-02T10:05:00Z",
      headRefOid: headSha,
      author: { login: OWNER, name: "Alex Doe" },
      latestReviews: {
        nodes: [
          {
            author: { login: "sam" },
            state: "APPROVED",
            submittedAt: "2026-06-01T08:00:00Z",
            commit: { oid: oldSha },
          },
        ],
      },
      reviews: {
        nodes: [
          {
            author: { login: "sam", avatarUrl: "https://avatars.example/sam" },
            state: "APPROVED",
            submittedAt: "2026-06-01T08:00:00Z",
            commit: { oid: oldSha },
          },
        ],
      },
      viewerLatestReview: null,
      viewerLatestReviewRequest: null,
      requestEvents: { nodes: [] },
      overall: { nodes: [{ commit: { statusCheckRollup: { state: "SUCCESS" } } }] },
      commits: { nodes: [{ commit: { statusCheckRollup: { contexts: { nodes: [] } } } }] },
    },
    OWNER,
  );
  assert.equal(state.state, "draft");
  assert.equal(state.updated_at, "2026-06-02T10:05:00Z");
  assert.equal(state.latest_review_at, "2026-06-01T08:00:00Z");
  assert.equal(state.approvals_on_head, 0);
});
