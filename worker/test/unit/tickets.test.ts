import assert from "node:assert/strict";
import { test } from "vitest";
import type { Env } from "../../src/env.ts";
import { pullRequest } from "../../src/github.ts";
import {
  botAuthorsOf,
  isBotAuthor,
  requestedByOf,
  rowPeopleOf,
  withTicketOwner,
} from "../../src/requester.ts";
import {
  type Ticket,
  allKeys,
  lookUpTickets,
  primaryTickets,
  resolvedTickets,
  rowTickets,
  ticketKeysOf,
  unresolved,
} from "../../src/tickets.ts";
import { prNode } from "../support/pr-node.ts";
import { stubFetch } from "../support/fake-fetch.ts";

test("a title's bracketed keys come first, each once, then keys only the branch names", () => {
  assert.deepEqual(
    ticketKeysOf("[ENG-1686] [CORE-12] Count the bonus once [ENG-1686]", "jai/core-12-bonus"),
    { title: ["ENG-1686", "CORE-12"], branch: [], body: [], mentions: [] },
  );
  assert.deepEqual(ticketKeysOf("fix: Count it once [ENG-1686, CORE-12]", "nm-663-a3-truid"), {
    title: ["ENG-1686", "CORE-12"],
    branch: ["NM-663"],
    body: [],
    mentions: [],
  });
});

test("a description links tickets as Linear does: magic words in body, bare issue URLs in mentions", () => {
  const body =
    "Fixes ENG-1, eng-3 and ENG-4.\n\nPart of: https://linear.app/acme/issue/OPS-9/retry\n" +
    "See https://linear.app/acme/issue/DOC-2 too. Reads UTF-8 names, refs #12, and fixed the bug in CORE-2.";
  assert.deepEqual(ticketKeysOf("Retry [ENG-1]", "alex/core-2-retry", body), {
    title: ["ENG-1"],
    branch: ["CORE-2"],
    body: ["ENG-3", "ENG-4", "OPS-9"],
    mentions: ["DOC-2"],
  });
  assert.deepEqual(ticketKeysOf("Retry", "alex/retry", "Closes ENG-5\nRelated to ENG-6").body, [
    "ENG-5",
    "ENG-6",
  ]);
  assert.deepEqual(ticketKeysOf("Retry", "alex/retry", "Retries UTF-8 names twice").body, []);
});

test("words that only look like keys are no tickets", () => {
  assert.deepEqual(ticketKeysOf("Read UTF-8 names (see RFC-3986)", "alex/retry"), {
    title: [],
    branch: [],
    body: [],
    mentions: [],
  });
  assert.deepEqual(ticketKeysOf("Bump to v2", "release-2026-01"), {
    title: [],
    branch: [],
    body: [],
    mentions: [],
  });
});

test("without Linear a title's keys show unresolved and a branch's key does not show at all", async () => {
  const keys = ticketKeysOf("Retry [ENG-1]", "core-2-retry");
  const issues = await lookUpTickets(allKeys(keys), {} as Env);
  assert.deepEqual(resolvedTickets(keys, issues), [unresolved("ENG-1")]);
  assert.deepEqual(rowTickets(keys, issues), [unresolved("ENG-1")]);
});

test("Linear's answer fills each ticket; a key it has no issue for is Not found, a branch's is dropped", async () => {
  const asked = stubFetch(() =>
    Response.json({
      data: {
        t0: {
          identifier: "ENG-1",
          title: "Retry uploads",
          url: "https://linear.app/acme/issue/ENG-1",
          state: { name: "In Review", type: "started", color: "#f2c94c" },
          assignee: { name: "Alex Doe" },
          labels: { nodes: [{ name: "not-ready" }, { name: "backend" }] },
        },
        t1: null,
        t2: null,
      },
      errors: [
        { message: "Entity not found: Issue", path: ["t1"] },
        { message: "Entity not found: Issue", path: ["t2"] },
      ],
    }),
  );
  const keys = ticketKeysOf("Retry [ENG-1] [ENG-404]", "fix-12-retry");
  const issues = await lookUpTickets(allKeys(keys), { LINEAR_API_KEY: "key" } as Env);
  const lookups = asked[0]?.graphql?.fields ?? [];
  assert.ok(lookups.some((field) => field.name === "issue" && field.args.id === "ENG-1"));
  assert.ok(
    lookups.every((issue) => issue.fields.some((field) => field.name === "assignee")),
    "Linear is asked who owns each ticket",
  );
  assert.ok(
    lookups.every((issue) => issue.fields.some((field) => field.name === "delegate")),
    "Linear is asked which agent each ticket is delegated to",
  );
  assert.ok(
    lookups.every((issue) => issue.fields.some((field) => field.name === "labels")),
    "Linear is asked each ticket's labels",
  );
  assert.deepEqual(resolvedTickets(keys, issues), [
    {
      key: "ENG-1",
      url: "https://linear.app/acme/issue/ENG-1",
      title: "Retry uploads",
      state: "In Review",
      state_type: "started",
      state_color: "#f2c94c",
      assignee: "Alex Doe",
      assignee_avatar: null,
      delegate: null,
      delegate_avatar: null,
      labels: ["not-ready", "backend"],
      found: true,
    },
    { ...unresolved("ENG-404"), found: false },
  ]);
  assert.deepEqual(
    rowTickets(keys, issues).map(({ key }) => key),
    ["ENG-1", "ENG-404"],
  );
});

test("issue131: a row keeps an unresolved title key instead of linking a branch or body ticket", () => {
  const keys = ticketKeysOf("Retry [ENG-404]", "core-2-retry", "Fixes OPS-9");
  const issues = new Map<string, Ticket>([
    ["CORE-2", { ...unresolved("CORE-2"), found: true }],
    ["OPS-9", { ...unresolved("OPS-9"), found: true }],
  ]);
  assert.deepEqual(rowTickets(keys, issues), [unresolved("ENG-404")]);

  issues.delete("CORE-2");
  const missing = { ...unresolved("ENG-404"), found: false };
  issues.set("ENG-404", missing);
  assert.deepEqual(rowTickets(keys, issues), [missing]);
});

test("issue131: a moved title ticket replaces an unresolved duplicate in its original position", () => {
  const keys = ticketKeysOf("Retry [NEW-20, ENG-1, OLD-10]", "core-2-retry");
  const moved = {
    ...unresolved("NEW-20"),
    found: true,
    url: "https://linear.app/acme/issue/NEW-20",
  };
  const issues = new Map([["OLD-10", moved]]);
  assert.deepEqual(rowTickets(keys, issues), [moved, unresolved("ENG-1")]);
});

test("without a title key a row shows the first confirmed branch or description ticket", () => {
  const found = (key: string) => ({ ...unresolved(key), title: key, found: true });
  const keys = ticketKeysOf("Retry", "core-2-retry", "Fixes OPS-9");
  const issuesOf = (known: string[]) =>
    new Map<string, Ticket>(known.map((key) => [key, found(key)] as const));
  const shown = (known: string[]) => rowTickets(keys, issuesOf(known)).map(({ key }) => key);
  assert.deepEqual(shown(["CORE-2", "OPS-9"]), ["CORE-2"]);
  assert.deepEqual(shown(["OPS-9"]), ["OPS-9"]);
  assert.deepEqual(shown([]), []);
});

test("a row keeps all title keys in order, including missing tickets", () => {
  const found = (key: string) => ({ ...unresolved(key), title: key, found: true });
  const keys = ticketKeysOf("fix: Do something [DEVOP-1, DEVOP-2]", "devop-3-retry", "Fixes OPS-9");
  const issues = new Map<string, Ticket>(
    ["DEVOP-1", "DEVOP-2", "DEVOP-3", "OPS-9"].map((key) => [key, found(key)] as const),
  );
  assert.deepEqual(
    rowTickets(keys, issues).map(({ key }) => key),
    ["DEVOP-1", "DEVOP-2"],
  );
  issues.set("DEVOP-1", { ...unresolved("DEVOP-1"), found: false });
  assert.deepEqual(
    rowTickets(keys, issues).map(({ key }) => key),
    ["DEVOP-1", "DEVOP-2"],
  );
});

test("Linear failing leaves every ticket unresolved, never Not found", async () => {
  stubFetch(() =>
    Response.json({ errors: [{ message: "Authentication required" }] }, { status: 401 }),
  );
  const issues = await lookUpTickets(["ENG-1"], { LINEAR_API_KEY: "key" } as Env);
  assert.deepEqual(resolvedTickets({ title: ["ENG-1"], branch: [], body: [] }, issues), [
    unresolved("ENG-1"),
  ]);
});

const bots = botAuthorsOf({ BOT_AUTHORS: " Atlas-Bot ,other" });
const atlas = { __typename: "User", login: "atlas-bot" };

test("a bot is a GitHub App, a [bot] login or an account BOT_AUTHORS names", () => {
  assert.equal(isBotAuthor(atlas, bots), true);
  assert.equal(isBotAuthor({ __typename: "Bot", login: "renovate" }, new Set()), true);
  assert.equal(isBotAuthor({ __typename: "User", login: "dependabot[bot]" }, new Set()), true);
  assert.equal(isBotAuthor({ __typename: "User", login: "alex" }, bots), false);
});

test("the human behind a bot: a co-author that is no coding agent, then Requested by, then an assignee", () => {
  const trailers = {
    nodes: [
      {
        commit: {
          message:
            "feat: x\n\nCo-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>\n" +
            "Co-authored-by: Art Doe <1234+artdoe@users.noreply.github.com>",
        },
      },
    ],
  };
  const assignees = {
    nodes: [
      { login: "other" },
      { login: "sam", name: "Sam Roe", avatarUrl: "https://avatars.example/sam" },
    ],
  };
  const node = { author: atlas, body: "Requested by: @octocat", trailers, assignees };
  assert.deepEqual(requestedByOf(node, bots), {
    login: "artdoe",
    name: "Art Doe",
    avatarUrl: "https://github.com/artdoe.png?size=80",
    source: "co_author",
  });
  assert.deepEqual(requestedByOf({ ...node, trailers: undefined }, bots), {
    login: "octocat",
    name: null,
    avatarUrl: "https://github.com/octocat.png?size=80",
    source: "body",
  });
  assert.deepEqual(
    requestedByOf(
      { ...node, trailers: undefined, body: "- **Requested by:** [Art Doe](https://x)" },
      bots,
    ),
    { login: null, name: "Art Doe", avatarUrl: null, source: "body" },
  );
  assert.deepEqual(requestedByOf({ ...node, trailers: undefined, body: "" }, bots), {
    login: "sam",
    name: "Sam Roe",
    avatarUrl: "https://avatars.example/sam",
    source: "assignee",
  });
  assert.equal(requestedByOf({ author: atlas, body: "" }, bots), null);
});

test("a detail says whether its author is a bot, who asked for it, and the tickets its title names", () => {
  const own = pullRequest(
    prNode({ title: "Retry [ENG-1]" }) as never,
    "jai",
    true,
    null,
    null,
    bots,
  );
  assert.equal(own.detail.authorIsBot, false);
  assert.equal(own.detail.requestedBy, null);
  assert.deepEqual(own.detail.tickets, [unresolved("ENG-1")]);
  const botNode = prNode({
    author: { __typename: "User", login: "atlas-bot", avatarUrl: "https://avatars.example/a" },
    body: "Requested by: @alex",
  });
  const bot = pullRequest(botNode as never, "jai", true, null, null, bots);
  assert.equal(bot.detail.authorIsBot, true);
  assert.equal(bot.detail.requestedBy?.login, "alex");
});

// An agent's machine account opened it on the branch of the agent's Linear session, for ENG-3414, which is Alex's
// and delegated to the agent. GitHub calls the account a user and no BOT_AUTHORS names it, so the PR's page said
// "agent-atlas wants …" with no one behind it.
test("an agent's PR on a delegated Linear ticket is the ticket assignee's, through the bot", async () => {
  stubFetch(() =>
    Response.json({
      data: {
        t0: {
          identifier: "ENG-3414",
          title: "Skip tests on release-only PRs",
          url: "https://linear.app/acme/issue/ENG-3414",
          state: { name: "In Review", type: "started", color: "#0f783c" },
          assignee: { name: "Alex Doe", avatarUrl: "https://avatars.example/alex" },
          delegate: { name: "Atlas", avatarUrl: "https://avatars.example/atlas" },
        },
      },
    }),
  );
  const keys = ticketKeysOf(
    "ci: Skip checks on release-only PRs [ENG-3414]",
    "linear-agent/eng-3414-fe57de41",
  );
  const tickets = resolvedTickets(
    keys,
    await lookUpTickets(allKeys(keys), { LINEAR_API_KEY: "key" } as Env),
  );
  const pr = pullRequest(
    prNode({
      author: { __typename: "User", login: "agent-atlas", avatarUrl: "https://avatars.example/a" },
      headRefName: "linear-agent/eng-3414-fe57de41",
      viewerDidAuthor: false,
    }) as never,
    "jai",
    true,
    null,
    null,
    new Set(),
  );
  // The agent as Linear has it, for the page to show: not its GitHub account's name or picture.
  assert.equal(tickets[0].delegate, "Atlas");
  assert.equal(tickets[0].delegate_avatar, "https://avatars.example/atlas");
  assert.equal(pr.detail.authorIsBot, false);
  const owned = withTicketOwner({ ...pr.detail, tickets });
  assert.equal(owned.authorIsBot, true);
  assert.deepEqual(owned.requestedBy, {
    login: null,
    name: "Alex Doe",
    avatarUrl: "https://avatars.example/alex",
    source: "linear",
  });
  // The viewer's own PR, or the assignee's, on that ticket is a person's.
  assert.equal(withTicketOwner({ ...pr.detail, isAuthor: true, tickets }).authorIsBot, false);
  const byAlex = { ...pr.detail, author: { login: "alex", name: "Alex Doe" }, tickets };
  assert.equal(withTicketOwner(byAlex).requestedBy, null);
  // Not delegated: a person's PR stays theirs.
  const mine = tickets.map((ticket) => ({ ...ticket, delegate: null }));
  assert.equal(withTicketOwner({ ...pr.detail, tickets: mine }).authorIsBot, false);
  // A known bot's PR names the ticket's assignee over a co-author, but a "Requested by" line wins.
  const bot = { ...pr.detail, authorIsBot: true, tickets: mine };
  const coAuthor = {
    login: "artdoe",
    name: "Art Doe",
    avatarUrl: null,
    source: "co_author" as const,
  };
  assert.equal(withTicketOwner({ ...bot, requestedBy: coAuthor }).requestedBy?.name, "Alex Doe");
  const asked = { login: "octocat", name: null, avatarUrl: null, source: "body" as const };
  assert.equal(withTicketOwner({ ...bot, requestedBy: asked }).requestedBy, asked);
});

// Jai, 2026-11-25: a PR an agent's account opened for a ticket that is someone's, with no Linear delegation, showed
// the account alone, on its page and in the list. The account is one BOT_AUTHORS names.
test("a row of a bot's PR names the ticket's owner, and the agent only where Linear delegated the ticket", () => {
  const ticket: Ticket = {
    key: "ENG-7",
    url: "https://linear.app/acme/issue/ENG-7",
    title: "Retry failed uploads",
    state: "In Review",
    state_type: "started",
    state_color: "#0f783c",
    assignee: "Alex Doe",
    assignee_avatar: "https://avatars.example/alex",
    delegate: null,
    delegate_avatar: null,
    labels: [],
    found: true,
  };
  const node = prNode({
    author: { __typename: "User", login: "atlas-bot", avatarUrl: "https://avatars.example/a" },
    viewerDidAuthor: false,
  });
  const byBot = pullRequest(node as never, "jai", true, null, null, bots).detail;
  const alex = {
    login: null,
    name: "Alex Doe",
    avatarUrl: "https://avatars.example/alex",
    source: "linear",
  };

  // An owner and no delegate: the person, and no agent.
  const owned = withTicketOwner({ ...byBot, tickets: [ticket] });
  assert.deepEqual(rowPeopleOf(owned), { requestedBy: alex });

  // An owner and a delegate: the person, and the agent as Linear has it.
  const delegated = {
    ...ticket,
    delegate: "Atlas",
    delegate_avatar: "https://avatars.example/atlas",
  };
  assert.deepEqual(rowPeopleOf(withTicketOwner({ ...byBot, tickets: [delegated] })), {
    requestedBy: alex,
    agent: { name: "Atlas", avatarUrl: "https://avatars.example/atlas" },
  });

  // Another ticket's delegate is not this person's agent.
  const others = { ...delegated, key: "SEC-12", assignee: "Mona Lisa" };
  assert.deepEqual(rowPeopleOf(withTicketOwner({ ...byBot, tickets: [ticket, others] })), {
    requestedBy: alex,
  });

  // No owner: the bot alone, as before.
  const unowned = { ...ticket, assignee: null, assignee_avatar: null };
  assert.deepEqual(rowPeopleOf(withTicketOwner({ ...byBot, tickets: [unowned] })), {});

  // A person's PR on someone else's ticket stays the person's.
  const byPerson = pullRequest(prNode() as never, "jai", true, null, null, bots).detail;
  assert.deepEqual(rowPeopleOf(withTicketOwner({ ...byPerson, tickets: [ticket] })), {});
});

test("a bot PR with an unassigned primary title ticket never falls through to an assigned body ticket", () => {
  const ticket = (key: string, fields: Partial<Ticket> = {}): Ticket => ({
    ...unresolved(key),
    url: `https://linear.app/acme/issue/${key}`,
    title: key,
    found: true,
    ...fields,
  });
  const body =
    "Fixes ENG-10.\n\nBackground context: https://linear.app/acme/issue/OLD-5/prior-work\n" +
    "Related to ENG-99.";
  const keys = ticketKeysOf("fix: Retry uploads [ENG-10]", "bot/eng-10-retry", body);
  const issues = new Map<string, Ticket>([
    ["ENG-10", ticket("ENG-10")],
    [
      "OLD-5",
      ticket("OLD-5", {
        assignee: "Sam Roe",
        assignee_avatar: "https://avatars.example/sam",
        delegate: "Atlas",
        delegate_avatar: "https://avatars.example/atlas",
      }),
    ],
    ["ENG-99", ticket("ENG-99", { assignee: "Mona Lisa", delegate: "Atlas" })],
  ]);
  const primary = primaryTickets(keys, issues);
  assert.deepEqual(
    primary.map(({ key }) => key),
    ["ENG-10"],
  );
  const botNode = prNode({
    title: "fix: Retry uploads [ENG-10]",
    headRefName: "bot/eng-10-retry",
    body,
    author: { __typename: "User", login: "atlas-bot", avatarUrl: "https://avatars.example/a" },
    viewerDidAuthor: false,
  });
  const detail = pullRequest(botNode as never, "jai", true, null, null, bots).detail;
  const owned = withTicketOwner({ ...detail, tickets: resolvedTickets(keys, issues) }, primary);
  assert.equal(owned.requestedBy, null);
  assert.deepEqual(rowPeopleOf(owned, primary), {});

  // Even when a bot PR already has a co-author or Requested-by human, a background ticket's delegate is ignored.
  const coAuthor = {
    login: "artdoe",
    name: "Art Doe",
    avatarUrl: null,
    source: "co_author" as const,
  };
  const withCoAuthor = withTicketOwner(
    { ...detail, requestedBy: coAuthor, tickets: resolvedTickets(keys, issues) },
    primary,
  );
  assert.deepEqual(withCoAuthor.requestedBy, coAuthor);
  assert.deepEqual(rowPeopleOf(withCoAuthor, primary), { requestedBy: coAuthor });
});

test("primary ticket tiers: branch beats body, magic-word body works without title/branch, bare URLs never attribute", () => {
  const ticket = (key: string, assignee: string | null = null): Ticket => ({
    ...unresolved(key),
    url: `https://linear.app/acme/issue/${key}`,
    title: key,
    assignee,
    found: true,
  });

  // Unassigned branch ticket does not fall through to assigned body ticket.
  const branchKeys = ticketKeysOf(
    "fix: Retry uploads",
    "bot/eng-10-retry",
    "Fixes ENG-99\nSee https://linear.app/acme/issue/OLD-5",
  );
  const branchIssues = new Map<string, Ticket>([
    ["ENG-10", ticket("ENG-10", null)],
    ["ENG-99", ticket("ENG-99", "Sam Roe")],
    ["OLD-5", ticket("OLD-5", "Mona Lisa")],
  ]);
  assert.deepEqual(
    primaryTickets(branchKeys, branchIssues).map(({ key }) => key),
    ["ENG-10"],
  );

  // Unresolved title ticket (Linear outage/miss) does not fall through to cached body ticket.
  const unresolvedTitleKeys = ticketKeysOf("fix: Retry [ENG-10]", "bot/retry", "Fixes ENG-99");
  assert.deepEqual(
    primaryTickets(unresolvedTitleKeys, new Map([["ENG-99", ticket("ENG-99", "Sam Roe")]])),
    [],
  );

  // Non-existent title key (`found: false`) falls through to a confirmed branch ticket.
  const missingTitleKeys = ticketKeysOf("fix: Retry [HTTP-404]", "bot/eng-7-retry");
  assert.deepEqual(
    primaryTickets(
      missingTitleKeys,
      new Map([
        ["HTTP-404", { ...unresolved("HTTP-404"), found: false }],
        ["ENG-7", ticket("ENG-7", "Alex Doe")],
      ]),
    ).map(({ key }) => key),
    ["ENG-7"],
  );

  // No title or branch tickets: magic-word body ref attributes, bare URL mention does not.
  const magicBodyKeys = ticketKeysOf(
    "fix: Retry uploads",
    "bot/retry-uploads",
    "Fixes ENG-7\n\nBackground: https://linear.app/acme/issue/OLD-5",
  );
  assert.deepEqual(
    primaryTickets(
      magicBodyKeys,
      new Map([
        ["ENG-7", ticket("ENG-7", "Alex Doe")],
        ["OLD-5", ticket("OLD-5", "Sam Roe")],
      ]),
    ).map(({ key }) => key),
    ["ENG-7"],
  );

  const mentionOnlyKeys = ticketKeysOf(
    "chore: Bump lockfile",
    "bot/bump-lockfile",
    "Context: https://linear.app/acme/issue/OLD-5/background",
  );
  const mentionIssues = new Map([["OLD-5", ticket("OLD-5", "Sam Roe")]]);
  assert.deepEqual(primaryTickets(mentionOnlyKeys, mentionIssues), []);
  // Bare URL still resolves on detail and row fallback, just never for ownership.
  assert.deepEqual(
    rowTickets(mentionOnlyKeys, mentionIssues).map(({ key }) => key),
    ["OLD-5"],
  );
});

test("a moved primary title ticket (OLD-10 -> NEW-20) keeps primary title status in rowTickets and withTicketOwner", () => {
  const moved: Ticket = {
    ...unresolved("NEW-20"),
    url: "https://linear.app/acme/issue/NEW-20",
    title: "Moved ticket",
    assignee: null,
    found: true,
  };
  const secondTitle: Ticket = {
    ...unresolved("ENG-2"),
    url: "https://linear.app/acme/issue/ENG-2",
    title: "Second title ticket",
    assignee: null,
    found: true,
  };
  const background: Ticket = {
    ...unresolved("OTHER-9"),
    url: "https://linear.app/acme/issue/OTHER-9",
    title: "Background context",
    assignee: "Sam Roe",
    delegate: "Atlas",
    found: true,
  };

  // Both title tickets stay on the row even when the first moved to a new Linear key; duplicate NEW-20 in body is deduped.
  const keys = ticketKeysOf(
    "fix: Retry [OLD-10, ENG-2]",
    "bot/new-20-retry",
    "See https://linear.app/acme/issue/OTHER-9",
  );
  const issues = new Map<string, Ticket>([
    ["OLD-10", moved],
    ["ENG-2", secondTitle],
    ["NEW-20", moved],
    ["OTHER-9", background],
  ]);
  assert.deepEqual(
    rowTickets(keys, issues).map(({ key }) => key),
    ["NEW-20", "ENG-2"],
  );
  assert.deepEqual(
    resolvedTickets(keys, issues).map(({ key }) => key),
    ["NEW-20", "ENG-2", "OTHER-9"],
  );

  // Unassigned moved title ticket does not fall through to OTHER-9.
  const botDetail = pullRequest(
    prNode({
      title: "fix: Retry [OLD-10, ENG-2]",
      headRefName: "bot/new-20-retry",
      body: "See https://linear.app/acme/issue/OTHER-9",
      author: { __typename: "User", login: "atlas-bot", avatarUrl: "https://avatars.example/a" },
      viewerDidAuthor: false,
    }) as never,
    "jai",
    true,
    null,
    null,
    bots,
  ).detail;
  const unassignedPrimary = primaryTickets(keys, issues);
  const unassignedOwned = withTicketOwner(
    { ...botDetail, tickets: resolvedTickets(keys, issues) },
    unassignedPrimary,
  );
  assert.equal(unassignedOwned.requestedBy, null);
  assert.deepEqual(rowPeopleOf(unassignedOwned, unassignedPrimary), {});

  // Assigned moved title ticket attributes its own assignee (and delegate), not OTHER-9's.
  const assignedMoved: Ticket = {
    ...moved,
    assignee: "Alex Doe",
    assignee_avatar: "https://avatars.example/alex",
    delegate: "Atlas",
    delegate_avatar: "https://avatars.example/atlas",
  };
  const assignedIssues = new Map<string, Ticket>([
    ["OLD-10", assignedMoved],
    ["ENG-2", secondTitle],
    ["NEW-20", assignedMoved],
    ["OTHER-9", background],
  ]);
  const assignedPrimary = primaryTickets(keys, assignedIssues);
  const assignedOwned = withTicketOwner(
    { ...botDetail, tickets: resolvedTickets(keys, assignedIssues) },
    assignedPrimary,
  );
  assert.deepEqual(assignedOwned.requestedBy, {
    login: null,
    name: "Alex Doe",
    avatarUrl: "https://avatars.example/alex",
    source: "linear",
  });
  assert.deepEqual(rowPeopleOf(assignedOwned, assignedPrimary), {
    requestedBy: assignedOwned.requestedBy,
    agent: { name: "Atlas", avatarUrl: "https://avatars.example/atlas" },
  });
});
