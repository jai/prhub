import { z } from "zod";
import type { Fetch } from "./oauth.ts";
import { type Env, isSet } from "./env.ts";
import { parseRepoFullName, prId, type PrId, type RepoFullName } from "./ids.ts";

const LINEAR = "https://api.linear.app/graphql";

/**
 * A Linear issue a PR names, in the shape of a list's ticket (`PRListTicket` in PRKit). `found` is null when the Worker
 * could not ask Linear (no `LINEAR_API_KEY`, or Linear did not answer), false when Linear has no such issue.
 */
export interface Ticket {
  key: string;
  url: string | null;
  title: string | null;
  state: string | null;
  state_type: string | null;
  state_color: string | null;
  /** Who the issue is assigned to in Linear: their name, null when no one is or Linear has not answered. */
  assignee: string | null;
  /** The assignee's picture in Linear; null as `assignee` is, or when they have none. */
  assignee_avatar: string | null;
  /** The agent the issue is delegated to in Linear (Linear delegates only to agents): its name, else null. */
  delegate: string | null;
  /** The delegate's picture in Linear; null as `delegate` is, or when it has none. */
  delegate_avatar: string | null;
  /** The issue's label names in Linear; empty when it has none or Linear has not answered. */
  labels: string[];
  found: boolean | null;
}

/** Each bracket in a title, `[ENG-1686]` or `[ENG-1686, CORE-12]`, and the keys inside it. */
const BRACKET = /\[([^\]]*)\]/g;
const KEY = /\b([A-Z][A-Z0-9]{1,9}-\d+)\b/g;
/** A key at the start of a branch or of one of its parts: `eng-1686-retry`, `alex/core-12`. Linear's team keys are short. */
const BRANCH_KEY = /(?:^|\/)([A-Za-z][A-Za-z0-9]{1,4}-\d+)(?=[-_/.]|$)/g;
/** A key or a Linear issue's URL, as a description names it. */
const BODY_REF = String.raw`(?:https://linear\.app/[\w-]+/issue/)?[A-Za-z][A-Za-z0-9]{1,9}-\d+\b`;
/**
 * Linear's magic words in a description, then the keys they name: `Fixes ENG-1`, `Part of ENG-1, ENG-2`, `Closes
 * https://linear.app/acme/issue/ENG-1/retry`. Linear links a PR to each.
 */
const MAGIC = new RegExp(
  String.raw`\b(?:clos(?:e[sd]?|ing)|fix(?:e[sd]|ing)?|resolv(?:e[sd]?|ing)|` +
    String.raw`complet(?:e[sd]?|ing)|refs?|references|part of|relate[sd] to|contributes to|towards?)\s*:?\s+` +
    String.raw`(${BODY_REF}(?:\s*(?:,|&|\band\b)\s*${BODY_REF})*)`,
  "gi",
);
/** A Linear issue's URL anywhere in a description. */
const LINEAR_URL = /https:\/\/linear\.app\/[\w-]+\/issue\/([A-Za-z][A-Za-z0-9]{1,9}-\d+)\b/g;
const BODY_KEY = /([A-Za-z][A-Za-z0-9]{1,9}-\d+)\b/g;

/**
 * Where a PR names its tickets, each key once: its title in brackets, then its branch, then its description's magic-word
 * links (`Fixes …`), then bare Linear URL mentions.
 */
export interface TicketKeys {
  title: string[];
  branch: string[];
  body: string[];
  /** Keys only mentioned as bare Linear URLs in the description (context/background links). */
  mentions?: string[];
}

/**
 * The keys a title names in brackets, then the ones only its branch names, then the ones only its description links
 * via Linear's magic words (`MAGIC`), then bare Linear issue URLs (`LINEAR_URL`), each once, in the order written.
 */
export function ticketKeysOf(title: string, branch: string, body = ""): TicketKeys {
  const inTitle = [...title.matchAll(BRACKET)].flatMap(([, inside]) =>
    [...inside.matchAll(KEY)].map(([key]) => key),
  );
  const fromTitle = [...new Set(inTitle)];
  const fromBranch = [
    ...new Set([...branch.matchAll(BRANCH_KEY)].map(([, key]) => key.toUpperCase())),
  ].filter((key) => !fromTitle.includes(key));
  const fromBody = [
    ...new Set(
      [...body.matchAll(MAGIC)].flatMap(([, refs]) =>
        [...refs.matchAll(BODY_KEY)].map(([key]) => key.toUpperCase()),
      ),
    ),
  ].filter((key) => !fromTitle.includes(key) && !fromBranch.includes(key));
  const fromMentions = [
    ...new Set([...body.matchAll(LINEAR_URL)].map(([, key]) => key.toUpperCase())),
  ].filter(
    (key) => !fromTitle.includes(key) && !fromBranch.includes(key) && !fromBody.includes(key),
  );
  return { title: fromTitle, branch: fromBranch, body: fromBody, mentions: fromMentions };
}

/** Every key, in order: what Linear is asked about. */
export function allKeys(keys: TicketKeys): string[] {
  return [...keys.title, ...keys.branch, ...keys.body, ...(keys.mentions ?? [])];
}

/** A key before Linear has been asked. */
export function unresolved(key: string): Ticket {
  return {
    key,
    url: null,
    title: null,
    state: null,
    state_type: null,
    state_color: null,
    assignee: null,
    assignee_avatar: null,
    delegate: null,
    delegate_avatar: null,
    labels: [],
    found: null,
  };
}

interface Issue {
  identifier: string;
  title: string;
  url: string;
  state: { name: string; type: string; color: string } | null;
  assignee: { name: string; avatarUrl?: string | null } | null;
  delegate?: { name: string; avatarUrl?: string | null } | null;
  labels?: { nodes?: { name?: string | null }[] | null } | null;
}

export interface LinearAnswer<Data> {
  data?: Data | null;
  errors?: { message?: string; path?: unknown[] }[];
}

export async function checkLinearKey(
  key: string,
  send: Fetch,
): Promise<"ok" | "invalid" | "unavailable"> {
  try {
    const response = await send(LINEAR, {
      method: "POST",
      headers: { Authorization: key, "Content-Type": "application/json" },
      body: JSON.stringify({ query: "query PRHubConnection { viewer { id } }" }),
      signal: AbortSignal.timeout(10_000),
    });
    if (response.status === 401 || response.status === 403) {
      return "invalid";
    }
    if (!response.ok) {
      return "unavailable";
    }
    const answer = z
      .object({
        data: z.object({ viewer: z.object({ id: z.string().min(1) }) }),
        errors: z.array(z.unknown()).optional(),
      })
      .safeParse(await response.json());
    return answer.success && !answer.data.errors?.length ? "ok" : "invalid";
  } catch {
    return "unavailable";
  }
}

/**
 * One GraphQL call to Linear with the Worker's `LINEAR_API_KEY`. Null without the key, or when Linear does not answer:
 * a failed request, or an HTTP error other than 400, which carries GraphQL's own errors.
 */
export async function askLinear<Data>(
  query: string,
  variables: Record<string, unknown>,
  env: Pick<Env, "LINEAR_API_KEY">,
): Promise<LinearAnswer<Data> | null> {
  if (!isSet(env.LINEAR_API_KEY)) {
    return null;
  }
  try {
    const response = await fetch(LINEAR, {
      method: "POST",
      headers: { Authorization: env.LINEAR_API_KEY, "Content-Type": "application/json" },
      body: JSON.stringify({ query, variables }),
    });
    return response.ok || response.status === 400
      ? ((await response.json()) as LinearAnswer<Data>)
      : null;
  } catch {
    return null;
  }
}

const MAX_LOOKUP_ROUNDS = 4;

function missingAliasesOf(errors: LinearAnswer<unknown>["errors"]): Set<string> {
  return new Set(
    (errors ?? [])
      .filter((error) => /not found/i.test(error.message ?? ""))
      .map((error) => error.path?.[0])
      .filter((alias): alias is string => typeof alias === "string"),
  );
}

/**
 * Each key's issue in one Linear call. A key Linear says it has no issue for is false; any other failure leaves every
 * key unasked (null), so a Linear outage never reads as "Not found". Linear's `Query.issue` is non-nullable, so a
 * single missing key bubbles `data: null` for the whole batch; missing aliases are recorded as `found: false` and the
 * remaining keys are retried in a bounded loop.
 */
export async function lookUpTickets(keys: string[], env: Env): Promise<Map<string, Ticket>> {
  const found = new Map<string, Ticket>();
  let remaining = [...new Set(keys)];
  for (let round = 0; round < MAX_LOOKUP_ROUNDS && remaining.length > 0; round += 1) {
    const fields = remaining.map(
      (key, index) =>
        `t${index}: issue(id: ${JSON.stringify(key)}) { identifier title url state { name type color } assignee { name avatarUrl } delegate { name avatarUrl } labels(first: 20) { nodes { name } } }`,
    );
    const answer = await askLinear<Record<string, Issue | null>>(
      `query { ${fields.join("\n")} }`,
      {},
      env,
    );
    if (!answer) {
      return found;
    }
    const missing = missingAliasesOf(answer.errors);
    if (answer.data) {
      remaining.forEach((key, index) => {
        const issue = answer.data?.[`t${index}`];
        if (issue) {
          found.set(key, {
            key: issue.identifier,
            url: issue.url,
            title: issue.title,
            state: issue.state?.name ?? null,
            state_type: issue.state?.type ?? null,
            state_color: issue.state?.color ?? null,
            assignee: issue.assignee?.name ?? null,
            assignee_avatar: issue.assignee?.avatarUrl ?? null,
            delegate: issue.delegate?.name ?? null,
            delegate_avatar: issue.delegate?.avatarUrl ?? null,
            labels: (issue.labels?.nodes ?? []).flatMap((label) =>
              label.name ? [label.name] : [],
            ),
            found: true,
          });
        } else if (missing.has(`t${index}`)) {
          found.set(key, { ...unresolved(key), found: false });
        }
      });
      return found;
    }
    if (missing.size === 0) {
      return found;
    }
    const next: string[] = [];
    remaining.forEach((key, index) => {
      if (missing.has(`t${index}`)) {
        found.set(key, { ...unresolved(key), found: false });
      } else {
        next.push(key);
      }
    });
    remaining = next;
  }
  return found;
}

/** Found tickets for `keys`, matched by requested key and deduplicated by canonical Linear identifier. */
function uniqueFound(keys: readonly string[], issues: ReadonlyMap<string, Ticket>): Ticket[] {
  const seen = new Set<string>();
  const found: Ticket[] = [];
  for (const key of keys) {
    const issue = issues.get(key);
    if (issue?.found === true) {
      const id = issue.key.toUpperCase();
      if (!seen.has(id)) {
        seen.add(id);
        found.push(issue);
      }
    }
  }
  return found;
}

/** Keep title keys even without a Linear answer, deduplicating moved tickets by their current identifier. */
function titleTickets(keys: TicketKeys, issues: ReadonlyMap<string, Ticket>): Map<string, Ticket> {
  const fromTitle = new Map<string, Ticket>();
  for (const key of keys.title) {
    const issue = issues.get(key) ?? unresolved(key);
    const id = issue.key.toUpperCase();
    const previous = fromTitle.get(id);
    // A later alias may resolve an earlier placeholder. Updating the map preserves title order.
    if (!previous || (previous.found !== true && issue.found === true)) {
      fromTitle.set(id, issue);
    }
  }
  return fromTitle;
}

/**
 * The tickets a PR shows: its title's keys as Linear has them, a title's key Linear lacks as Not found, and a key only
 * the branch or description names only once Linear has it, since a branch's `fix-12` may be no ticket at all.
 */
export function resolvedTickets(keys: TicketKeys, issues: ReadonlyMap<string, Ticket>): Ticket[] {
  const tickets = titleTickets(keys, issues);
  for (const key of [...keys.branch, ...keys.body, ...(keys.mentions ?? [])]) {
    const issue = issues.get(key);
    if (issue?.found === true) {
      const id = issue.key.toUpperCase();
      if (!tickets.has(id)) {
        tickets.set(id, issue);
      }
    }
  }
  return [...tickets.values()];
}

/**
 * The PR's primary tickets for requester and delegate attribution: its title's found tickets when the title names any
 * real or unresolved ticket; else its branch's found tickets; else its description's magic-word (`Fixes …`) found
 * tickets. Bare Linear URL mentions are never primary, and a PR with a title or branch ticket never falls through to
 * body tickets. Matched by requested key so moved tickets keep their primary status.
 */
export function primaryTickets(keys: TicketKeys, issues: ReadonlyMap<string, Ticket>): Ticket[] {
  if (keys.title.some((key) => issues.get(key)?.found !== false)) {
    return uniqueFound(keys.title, issues);
  }
  const fromBranch = uniqueFound(keys.branch, issues);
  if (fromBranch.length > 0) {
    return fromBranch;
  }
  return uniqueFound(keys.body, issues);
}

/**
 * A row shows its title's tickets in order, including unresolved keys. Only a title without keys falls back to
 * the first confirmed branch or description ticket.
 */
export function rowTickets(keys: TicketKeys, issues: ReadonlyMap<string, Ticket>): Ticket[] {
  if (keys.title.length > 0) {
    return [...titleTickets(keys, issues).values()];
  }
  return uniqueFound([...keys.branch, ...keys.body, ...(keys.mentions ?? [])], issues).slice(0, 1);
}

/** A pull request attached to one or more of the viewer's open assigned Linear tickets. */
export interface AssignedSeedPullRequest {
  id: PrId;
  repo: RepoFullName;
  number: number;
  ticketKeys: string[];
}

/** The viewer's Linear display name and the candidate open PRs attached to their open assigned tickets. */
export interface AssignedTicketSeed {
  viewerName: string | null;
  pullRequests: AssignedSeedPullRequest[];
}

export const ASSIGNED_TICKETS_LIMIT = 100;
export const ASSIGNED_TICKET_ATTACHMENTS_LIMIT = 20;
export const ASSIGNED_SEED_PRS_MAX = 100;

const GITHUB_PR_URL =
  /^https:\/\/github\.com\/([A-Za-z0-9][A-Za-z0-9-]{0,38})\/([A-Za-z0-9_.-]{1,100})\/pull\/(\d{1,8})(?:[/?#].*)?$/;

const ASSIGNED_TICKET_PULLS_QUERY = `query PRHubAssignedTicketPulls($first: Int!, $attachmentsFirst: Int!) {
  viewer {
    name
    assignedIssues(
      first: $first
      filter: { state: { type: { nin: ["completed", "canceled", "duplicate"] } }, attachments: { some: {} } }
      orderBy: updatedAt
    ) {
      nodes {
        identifier
        attachments(first: $attachmentsFirst) {
          nodes { url metadata }
        }
      }
    }
  }
}`;

const AttachmentMetadataSchema = z
  .object({
    status: z.string().nullish(),
    closedAt: z.string().nullish(),
    mergedAt: z.string().nullish(),
  })
  .loose();

const AssignedTicketPullsSchema = z.object({
  viewer: z
    .object({
      name: z.string().nullish(),
      assignedIssues: z
        .object({
          nodes: z
            .array(
              z.object({
                identifier: z.string().min(1),
                attachments: z
                  .object({
                    nodes: z
                      .array(
                        z.object({
                          url: z.string().nullish(),
                          metadata: z.unknown().optional(),
                        }),
                      )
                      .nullish(),
                  })
                  .nullish(),
              }),
            )
            .nullish(),
        })
        .nullish(),
    })
    .nullish(),
});

function isClosedPullAttachment(metadata: unknown): boolean {
  const parsed = AttachmentMetadataSchema.safeParse(metadata);
  if (!parsed.success) {
    return false;
  }
  const status = parsed.data.status?.trim().toLowerCase();
  if (status === "closed" || status === "merged") {
    return true;
  }
  return Boolean(parsed.data.closedAt) || Boolean(parsed.data.mergedAt);
}

/** Parses `viewer.assignedIssues` into deduplicated, bounded candidate PR refs, omitting attachments Linear already marks closed or merged. */
export function parseAssignedTicketSeed(data: unknown): AssignedTicketSeed | null {
  const parsed = AssignedTicketPullsSchema.safeParse(data);
  if (!parsed.success || !parsed.data.viewer) {
    return null;
  }
  const viewerName = parsed.data.viewer.name?.trim() || null;
  const byLowerId = new Map<string, AssignedSeedPullRequest>();
  for (const issue of parsed.data.viewer.assignedIssues?.nodes ?? []) {
    const ticketKey = issue.identifier.toUpperCase();
    for (const attachment of issue.attachments?.nodes ?? []) {
      if (!attachment.url || isClosedPullAttachment(attachment.metadata)) {
        continue;
      }
      const match = GITHUB_PR_URL.exec(attachment.url);
      if (!match) {
        continue;
      }
      const repo = parseRepoFullName(`${match[1]}/${match[2]}`);
      const number = Number(match[3]);
      if (!repo || !Number.isInteger(number) || number <= 0) {
        continue;
      }
      const id = prId(repo, number);
      const lower = id.toLowerCase();
      const existing = byLowerId.get(lower);
      if (existing) {
        if (!existing.ticketKeys.includes(ticketKey)) {
          existing.ticketKeys.push(ticketKey);
        }
        continue;
      }
      if (byLowerId.size >= ASSIGNED_SEED_PRS_MAX) {
        continue;
      }
      byLowerId.set(lower, { id, repo, number, ticketKeys: [ticketKey] });
    }
  }
  return { viewerName, pullRequests: [...byLowerId.values()] };
}

/** Reads the viewer's open assigned Linear tickets and their attached non-closed GitHub PRs in one GraphQL call. */
export async function fetchAssignedTicketSeed(
  env: Pick<Env, "LINEAR_API_KEY">,
): Promise<AssignedTicketSeed | null> {
  const answer = await askLinear<unknown>(
    ASSIGNED_TICKET_PULLS_QUERY,
    { first: ASSIGNED_TICKETS_LIMIT, attachmentsFirst: ASSIGNED_TICKET_ATTACHMENTS_LIMIT },
    env,
  );
  if (!answer?.data) {
    return null;
  }
  return parseAssignedTicketSeed(answer.data);
}
