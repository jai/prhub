import assert from "node:assert/strict";
import { test } from "vitest";
import type { Env } from "../../../src/env.ts";
import { readPullRequests } from "../../../src/github.ts";
import { prId, repoOf } from "../../../src/ids.ts";
import { cachedTickets, createTicketsTable } from "../../../src/ticket-cache.ts";
import { lookUpTickets } from "../../../src/tickets.ts";
import { stubFetch } from "../../support/fake-fetch.ts";
import { memorySql } from "../../support/memory-sql.ts";
import { prNode } from "../../support/pr-node.ts";

const REPO = repoOf("acme/app");

interface LinearIssueStub {
  identifier: string;
  title: string;
  url: string;
  state: { name: string; type: string; color: string };
  assignee: { name: string; avatarUrl: string | null } | null;
  delegate: { name: string; avatarUrl: string | null } | null;
  labels: { nodes: { name: string }[] };
}

function issue(
  identifier: string,
  fields: Partial<Pick<LinearIssueStub, "title" | "assignee" | "delegate">> = {},
): LinearIssueStub {
  return {
    identifier,
    title: fields.title ?? identifier,
    url: `https://linear.app/acme/issue/${identifier}`,
    state: { name: "In Review", type: "started", color: "#0f783c" },
    assignee: fields.assignee ?? null,
    delegate: fields.delegate ?? null,
    labels: { nodes: [] },
  };
}

function stubGitHubAndLinear(
  nodes: Record<string, ReturnType<typeof prNode>>,
  linearByKey: Record<string, LinearIssueStub | null>,
): void {
  stubFetch((asked) => {
    if (asked.url === "https://api.github.com/graphql") {
      return Response.json({
        data: Object.fromEntries(
          Object.entries(nodes).map(([alias, node]) => [alias, { pullRequest: node }]),
        ),
      });
    }
    if (asked.url.startsWith("https://api.github.com/repos/")) {
      return new Response("Not Found", { status: 404 });
    }
    if (asked.url === "https://api.linear.app/graphql") {
      const fields = asked.graphql?.fields ?? [];
      const data: Record<string, LinearIssueStub | null> = {};
      const errors: { message: string; path: string[] }[] = [];
      for (const field of fields) {
        const key = String(field.args.id ?? "");
        const resolved = linearByKey[key] ?? null;
        data[field.alias] = resolved;
        if (!resolved) {
          errors.push({ message: "Entity not found: Issue", path: [field.alias] });
        }
      }
      return Response.json(errors.length > 0 ? { data, errors } : { data });
    }
    return new Response("Unexpected URL", { status: 500 });
  });
}

function testEnv(): Env {
  return {
    GITHUB_TOKEN: "ghp_test",
    GITHUB_LOGIN: "jai",
    BOT_AUTHORS: "atlas-bot",
    LINEAR_API_KEY: "lin_api_test",
  } as Env;
}

test("issue131: both row ticket fields keep a missing title key while detail retains related links", async () => {
  const env = testEnv();
  const ref = { id: prId(REPO, 131), repo: REPO, number: 131 };
  stubGitHubAndLinear(
    {
      p0: prNode({
        number: 131,
        title: "Retry [ENG-404]",
        headRefName: "core-2-retry",
        body: "Refs OPS-9",
      }),
    },
    { "ENG-404": null, "CORE-2": issue("CORE-2"), "OPS-9": issue("OPS-9") },
  );

  const read = await readPullRequests([ref], env, new Set(), (keys) => lookUpTickets(keys, env));
  const pr = read.get(ref.id);
  assert.ok(pr);
  assert.equal(pr.ticket?.key, "ENG-404");
  assert.equal(pr.ticket.found, false);
  assert.equal(pr.ticket.url, null);
  assert.deepEqual(pr.tickets, [pr.ticket]);
  assert.deepEqual(
    pr.detail.tickets.map(({ key }) => key),
    ["ENG-404", "CORE-2", "OPS-9"],
  );
});

test("readPullRequests does not attribute a bot PR with an unassigned title ticket to a body-only background ticket", async () => {
  const sql = memorySql();
  createTicketsTable(sql);
  const env = testEnv();
  const ref = { id: prId(REPO, 41), repo: REPO, number: 41 };

  stubGitHubAndLinear(
    {
      p0: prNode({
        number: 41,
        title: "fix: Handle retry jitter [ENG-10]",
        headRefName: "bot/eng-10-retry-jitter",
        body: "Historical context from https://linear.app/acme/issue/HIST-99/original-design.",
        author: { __typename: "User", login: "atlas-bot", avatarUrl: "https://avatars.example/a" },
        viewerDidAuthor: false,
      }),
    },
    {
      "ENG-10": issue("ENG-10", { title: "Handle retry jitter", assignee: null, delegate: null }),
      "HIST-99": issue("HIST-99", {
        title: "Original design",
        assignee: { name: "Sam Roe", avatarUrl: "https://avatars.example/sam" },
        delegate: { name: "Atlas", avatarUrl: "https://avatars.example/atlas" },
      }),
    },
  );

  const read = await readPullRequests([ref], env, new Set(), (keys) =>
    cachedTickets(sql, keys, 1_000, (stale) => lookUpTickets(stale, env)),
  );
  const pr = read.get(ref.id);
  assert.ok(pr);
  assert.equal(pr.detail.authorIsBot, true);
  assert.equal(pr.detail.requestedBy, null);
  assert.equal(pr.status?.requestedBy, undefined);
  assert.equal(pr.status?.agent, undefined);
  assert.deepEqual(
    pr.tickets.map(({ key }) => key),
    ["ENG-10"],
  );
  assert.deepEqual(
    pr.detail.tickets.map(({ key }) => key),
    ["ENG-10", "HIST-99"],
  );
});

test("readPullRequests keeps a moved primary title ticket (OLD-10 -> NEW-20) primary in rowTickets, withTicketOwner, and rowPeopleOf", async () => {
  const sql = memorySql();
  createTicketsTable(sql);
  const env = testEnv();
  const unassignedRef = { id: prId(REPO, 42), repo: REPO, number: 42 };
  const assignedRef = { id: prId(REPO, 43), repo: REPO, number: 43 };

  stubGitHubAndLinear(
    {
      p0: prNode({
        number: 42,
        title: "fix: Unassigned moved ticket [OLD-10]",
        headRefName: "bot/old-10-fix",
        body: "Background: https://linear.app/acme/issue/HIST-99/context",
        author: { __typename: "User", login: "atlas-bot", avatarUrl: "https://avatars.example/a" },
        viewerDidAuthor: false,
      }),
      p1: prNode({
        number: 43,
        title: "fix: Assigned moved ticket [OLD-11, ENG-2]",
        headRefName: "bot/new-21-fix",
        body: "Background: https://linear.app/acme/issue/HIST-99/context",
        author: { __typename: "User", login: "atlas-bot", avatarUrl: "https://avatars.example/a" },
        viewerDidAuthor: false,
      }),
    },
    {
      "OLD-10": issue("NEW-20", { title: "Moved unassigned", assignee: null, delegate: null }),
      "OLD-11": issue("NEW-21", {
        title: "Moved assigned",
        assignee: { name: "Alex Doe", avatarUrl: "https://avatars.example/alex" },
        delegate: { name: "Atlas", avatarUrl: "https://avatars.example/atlas" },
      }),
      "NEW-21": issue("NEW-21", {
        title: "Moved assigned",
        assignee: { name: "Alex Doe", avatarUrl: "https://avatars.example/alex" },
        delegate: { name: "Atlas", avatarUrl: "https://avatars.example/atlas" },
      }),
      "ENG-2": issue("ENG-2", { title: "Companion ticket", assignee: null, delegate: null }),
      "HIST-99": issue("HIST-99", {
        title: "Background context",
        assignee: { name: "Sam Roe", avatarUrl: "https://avatars.example/sam" },
        delegate: { name: "OtherAgent", avatarUrl: null },
      }),
    },
  );

  const read = await readPullRequests([unassignedRef, assignedRef], env, new Set(), (keys) =>
    cachedTickets(sql, keys, 1_000, (stale) => lookUpTickets(stale, env)),
  );

  // Unassigned moved title ticket stays on the row as NEW-20 and does NOT fall through to HIST-99.
  const unassigned = read.get(unassignedRef.id);
  assert.ok(unassigned);
  assert.deepEqual(
    unassigned.tickets.map(({ key }) => key),
    ["NEW-20"],
  );
  assert.equal(unassigned.detail.requestedBy, null);
  assert.equal(unassigned.status?.requestedBy, undefined);
  assert.equal(unassigned.status?.agent, undefined);

  // Assigned moved title ticket stays primary on the row alongside ENG-2 (deduped against branch NEW-21) and attributes Alex + Atlas.
  const assigned = read.get(assignedRef.id);
  assert.ok(assigned);
  assert.deepEqual(
    assigned.tickets.map(({ key }) => key),
    ["NEW-21", "ENG-2"],
  );
  assert.deepEqual(assigned.detail.requestedBy, {
    login: null,
    name: "Alex Doe",
    avatarUrl: "https://avatars.example/alex",
    source: "linear",
  });
  assert.deepEqual(assigned.status?.requestedBy, assigned.detail.requestedBy);
  assert.deepEqual(assigned.status?.agent, {
    name: "Atlas",
    avatarUrl: "https://avatars.example/atlas",
  });
});
