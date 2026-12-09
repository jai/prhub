import assert from "node:assert/strict";
import { test } from "vitest";
import type { Env } from "../../../src/env.ts";
import { readPullRequests } from "../../../src/github.ts";
import { prId, repoOf } from "../../../src/ids.ts";
import {
  ASSIGNED_SEED_FRESH_MS,
  cachedAssignedTicketSeed,
  cachedTickets,
  createTicketsTable,
  pruneClosedSeedPullRequests,
  readCachedAssignedTicketSeed,
  resetTickets,
} from "../../../src/ticket-cache.ts";
import { type AssignedTicketSeed, lookUpTickets } from "../../../src/tickets.ts";
import { stubFetch } from "../../support/fake-fetch.ts";
import { memorySql } from "../../support/memory-sql.ts";
import { prNode } from "../../support/pr-node.ts";

const REPO = repoOf("acme/infra");

function seedSql() {
  const sql = memorySql();
  sql.exec(
    "CREATE TABLE pull_requests (id TEXT PRIMARY KEY, repo TEXT, number INTEGER, list TEXT, ticket TEXT, tickets TEXT, ticket_keys TEXT)",
  );
  createTicketsTable(sql);
  return sql;
}

test("assigned ticket seed caches for its TTL, prunes closed PRs, survives outages, and clears on resetTickets", async () => {
  const sql = seedSql();
  const seed: AssignedTicketSeed = {
    viewerName: "Alex Doe",
    pullRequests: [
      { id: prId(REPO, 20), repo: REPO, number: 20, ticketKeys: ["OPS-101"] },
      { id: prId(REPO, 11), repo: REPO, number: 11, ticketKeys: ["OPS-101"] },
    ],
  };
  let calls = 0;
  const first = await cachedAssignedTicketSeed(
    sql,
    1_000,
    async () => {
      calls += 1;
      return seed;
    },
    "conn-a",
  );
  assert.deepEqual(first, seed);
  assert.equal(calls, 1);

  const second = await cachedAssignedTicketSeed(
    sql,
    1_000 + ASSIGNED_SEED_FRESH_MS - 1,
    async () => {
      calls += 1;
      return { viewerName: "Other", pullRequests: [] };
    },
    "conn-a",
  );
  assert.deepEqual(second, seed);
  assert.equal(calls, 1, "cached seed does not re-query Linear inside TTL");

  pruneClosedSeedPullRequests(sql, "conn-a", new Set([prId(REPO, 11)]));
  assert.deepEqual(readCachedAssignedTicketSeed(sql, "conn-a").pullRequests, [
    { id: prId(REPO, 20), repo: REPO, number: 20, ticketKeys: ["OPS-101"] },
  ]);

  let outageCalls = 0;
  const duringOutage = await cachedAssignedTicketSeed(
    sql,
    1_000 + ASSIGNED_SEED_FRESH_MS + 1,
    async () => {
      outageCalls += 1;
      return null;
    },
    "conn-a",
  );
  assert.equal(outageCalls, 1);
  assert.equal(duringOutage.pullRequests.length, 1, "outage preserves cached open seed");

  await cachedAssignedTicketSeed(
    sql,
    1_000 + ASSIGNED_SEED_FRESH_MS + 2,
    async () => {
      outageCalls += 1;
      return null;
    },
    "conn-a",
  );
  assert.equal(outageCalls, 1, "outage backs off for the full TTL");

  resetTickets(sql);
  assert.deepEqual(readCachedAssignedTicketSeed(sql, "conn-a"), {
    viewerName: null,
    pullRequests: [],
  });
});

test("readPullRequests indexes bot-authored draft and non-draft PRs on assigned tickets as mine, carries draft:true, and drops closed PRs", async () => {
  const sql = seedSql();
  const env = {
    GITHUB_TOKEN: "ghp_test",
    GITHUB_LOGIN: "alex",
    BOT_AUTHORS: "build-bot",
    LINEAR_API_KEY: "lin_api_test",
  } as Env;

  const botDraftRef = { id: prId(REPO, 20), repo: REPO, number: 20 };
  const botReadyRef = { id: prId(REPO, 30), repo: REPO, number: 30 };
  const botClosedRef = { id: prId(REPO, 11), repo: REPO, number: 11 };
  const ownDraftRef = { id: prId(REPO, 50), repo: REPO, number: 50 };

  const nodes: Record<string, ReturnType<typeof prNode>> = {
    p0: prNode({
      number: 20,
      title: "feat: Sync deployment settings [OPS-101]",
      headRefName: "agent/ops-101-single",
      repository: { nameWithOwner: "acme/infra", viewerDefaultMergeMethod: "SQUASH" },
      state: "OPEN",
      isDraft: true,
      author: { __typename: "User", login: "build-bot", avatarUrl: "https://avatars.example/bot" },
      viewerDidAuthor: false,
      reviewRequests: { nodes: [] },
    }),
    p1: prNode({
      number: 30,
      title: "feat: Update service routing entries [OPS-102]",
      headRefName: "agent/ops-102-routing",
      repository: { nameWithOwner: "acme/infra", viewerDefaultMergeMethod: "SQUASH" },
      state: "OPEN",
      isDraft: false,
      author: { __typename: "User", login: "build-bot", avatarUrl: "https://avatars.example/bot" },
      viewerDidAuthor: false,
      reviewRequests: { nodes: [] },
    }),
    p2: prNode({
      number: 11,
      title: "feat: Superseded draft [OPS-101]",
      headRefName: "agent/ops-101-old",
      repository: { nameWithOwner: "acme/infra", viewerDefaultMergeMethod: "SQUASH" },
      state: "CLOSED",
      isDraft: true,
      author: { __typename: "User", login: "build-bot", avatarUrl: "https://avatars.example/bot" },
      viewerDidAuthor: false,
      reviewRequests: { nodes: [] },
    }),
    p3: prNode({
      number: 50,
      title: "wip: Draft attached in Linear without key in title",
      headRefName: "alex/wip-work",
      repository: { nameWithOwner: "acme/infra", viewerDefaultMergeMethod: "SQUASH" },
      state: "OPEN",
      isDraft: true,
      author: { __typename: "User", login: "alex", avatarUrl: "https://avatars.example/alex" },
      viewerDidAuthor: true,
      reviewRequests: { nodes: [] },
    }),
  };

  stubFetch((request) => {
    if (request.url === "https://api.github.com/graphql") {
      return Response.json({
        data: Object.fromEntries(
          Object.entries(nodes).map(([alias, node]) => [alias, { pullRequest: node }]),
        ),
      });
    }
    if (request.url.startsWith("https://api.github.com/repos/")) {
      return new Response("Not Found", { status: 404 });
    }
    if (request.url === "https://api.linear.app/graphql") {
      const fields = request.graphql?.fields ?? [];
      const data = Object.fromEntries(
        fields.map((field) => {
          const key = String(field.args.id ?? "");
          return [
            field.alias,
            {
              identifier: key,
              title: `Ticket ${key}`,
              url: `https://linear.app/acme/issue/${key}`,
              state: { name: "In Progress", type: "started", color: "#f2c94c" },
              assignee: { name: "Alex Doe", avatarUrl: "https://avatars.example/alex" },
              delegate: { name: "AutoBot", avatarUrl: "https://avatars.example/bot" },
              labels: { nodes: [] },
            },
          ];
        }),
      );
      return Response.json({ data });
    }
    return new Response("Unexpected URL", { status: 500 });
  });

  const seededTicketKeys = new Map<string, readonly string[]>([
    [botDraftRef.id.toLowerCase(), ["OPS-101"]],
    [botReadyRef.id.toLowerCase(), ["OPS-102"]],
    [botClosedRef.id.toLowerCase(), ["OPS-101"]],
    [ownDraftRef.id.toLowerCase(), ["OPS-103"]],
  ]);

  const read = await readPullRequests(
    [botDraftRef, botReadyRef, botClosedRef, ownDraftRef],
    env,
    new Set(),
    (keys) => cachedTickets(sql, keys, 1_000, (stale) => lookUpTickets(stale, env)),
    undefined,
    { viewerLinearName: "Alex Doe", seededTicketKeys },
  );

  const botDraft = read.get(botDraftRef.id);
  assert.ok(botDraft);
  assert.equal(botDraft.status?.list, "mine");
  assert.equal(botDraft.status?.draft, true);
  assert.equal(botDraft.detail.state, "draft");
  assert.equal(botDraft.detail.authorIsBot, true);
  assert.equal(botDraft.status?.requestedBy?.name, "Alex Doe");
  assert.equal(botDraft.status?.agent?.name, "AutoBot");
  assert.deepEqual(
    botDraft.tickets.map(({ key }) => key),
    ["OPS-101"],
  );

  const botReady = read.get(botReadyRef.id);
  assert.ok(botReady);
  assert.equal(botReady.status?.list, "mine");
  assert.equal(botReady.status?.draft, false);
  assert.equal(botReady.detail.state, "open");
  assert.equal(botReady.status?.requestedBy?.name, "Alex Doe");

  const botClosed = read.get(botClosedRef.id);
  assert.ok(botClosed);
  assert.equal(botClosed.status, null, "closed PR stays out of the index");

  const ownDraft = read.get(ownDraftRef.id);
  assert.ok(ownDraft);
  assert.equal(ownDraft.status?.list, "mine");
  assert.equal(ownDraft.status?.draft, true);
  assert.equal(ownDraft.detail.state, "draft");
  assert.deepEqual(
    ownDraft.tickets.map(({ key }) => key),
    ["OPS-103"],
    "seeded Linear ticket attaches to the row even when omitted from title/branch/body",
  );
});
