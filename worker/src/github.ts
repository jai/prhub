import { type Env, githubLogin, isSet } from "./env.ts";
import { renewAfterUnauthorized } from "./account-of.ts";
import { type ChangeRequestInfo, changeRequestInfoOf, sameLogin } from "./change-request.ts";
import { gitHubReserveOf, limitsOf } from "./limits.ts";
import { backoffOf, heldBackoff, holdBackoff, observe, stops, waitAnswer } from "./rate-limit.ts";
import { eachGroup, readGroups, searchGroups } from "./read-app.ts";
import {
  parseSha,
  prId,
  type PrId,
  repoOf,
  type RepoFullName,
  repoParts,
  type Revision,
  revisionOf,
  type Sha,
  shaOf,
} from "./ids.ts";
import { type GitHubCache, peopleOf } from "./policy-github.ts";
import { PEOPLE_FIELDS, type PeopleDecision, type PeopleNode } from "./policy-people.ts";
import {
  botAuthorsOf,
  isBotAuthor,
  isBotOwnedByViewer,
  type RequestedBy,
  requestedByOf,
  type RowAgent,
  rowPeopleOf,
  withTicketOwner,
} from "./requester.ts";
import {
  allKeys,
  lookUpTickets,
  primaryTickets,
  resolvedTickets,
  rowTickets,
  type Ticket,
  type TicketKeys,
  ticketKeysOf,
} from "./tickets.ts";
import type { OpenPullRequestBranch } from "./stacks.ts";
import type {
  CheckState,
  ChecksSummary,
  MergeState,
  OpenList,
  PolicyState,
  PullRequestState,
  ReviewState,
} from "./vocab.ts";

export type { CheckState };

/** What a search says about a PR: enough to tell whether the index is behind. */
export interface Listing {
  id: PrId;
  repo: RepoFullName;
  number: number;
  version: string;
  /** Found only by the search for what Jai reviewed. */
  reviewedOnly: boolean;
  /** Present when the listing source observed GitHub's live draft flag. */
  isDraft?: boolean;
}

export interface PullRequestRef {
  id: PrId;
  repo: RepoFullName;
  number: number;
}

interface Author {
  login: string;
  avatarUrl: string;
}

interface Comment {
  id: string;
  /** GitHub's number for it, as a link to it names it. Absent in a detail stored before it was read. */
  databaseId?: number | null;
  author: Author | null;
  body: string;
  createdAt: string;
}

interface Rollup {
  contexts: {
    pageInfo?: { hasNextPage: boolean };
    nodes: {
      __typename: string;
      name?: string;
      context?: string;
      status?: string;
      conclusion?: string | null;
      state?: string;
      description?: string | null;
      detailsUrl?: string | null;
      targetUrl?: string | null;
      startedAt?: string | null;
      isRequired?: boolean;
      checkSuite?: { workflowRun: { workflow: { name: string } } | null } | null;
    }[];
  };
}

type Context = Rollup["contexts"]["nodes"][number];

export interface Check {
  name: string;
  state: CheckState;
  url: string | null;
  /** GitHub holds the merge for this check. */
  required: boolean;
  /** The Actions workflow that ran it; null for a commit status or an app's check. The app tells same-named checks apart
   * by it and groups a job's matrix legs within it. */
  workflow: string | null;
}

/** PolicyBot's status on the head, in its own words. The reasons stay on the page `url` opens. */
export interface Policy {
  state: PolicyState;
  description: string | null;
  url: string | null;
  /** GitHub holds the merge for it. */
  required: boolean;
}

/** One person or team on a PR's review: their latest review's state, or `REQUESTED` while they are waited on. */
export interface Reviewer {
  login: string;
  avatarUrl: string | null;
  state: string;
  /** Present when this pending reviewer is a GitHub team: its slug for REST `team_reviewers`. */
  teamSlug?: string;
}

/** Everything the phone shows about a PR but its diff. */
export interface Detail {
  id: string;
  url: string;
  state: PullRequestState;
  head: string;
  base: string;
  headBranch: string;
  /** When it was opened, draft or not. GitHub's `createdAt`; absent in a detail stored before it was read. */
  createdAt: string;
  author: (Author & { __typename: string; name?: string | null }) | null;
  isAuthor: boolean;
  /**
   * The author is a bot (`isBotAuthor`): a GitHub App, a `[bot]` login, or an account `BOT_AUTHORS` names; or the PR
   * is an agent's on a Linear ticket delegated to it (`withTicketOwner`).
   */
  authorIsBot: boolean;
  /**
   * The human a bot opened it for, where one is recorded (`requestedByOf`), its Linear ticket's assignee first
   * (`withTicketOwner`); null for a person's own PR.
   */
  requestedBy: RequestedBy | null;
  /** The Linear issues its title (in brackets), branch and description name, as Linear has them (`resolvedTickets`). */
  tickets: Ticket[];
  body: string;
  additions: number;
  deletions: number;
  changedFiles: number;
  /** GitHub's decision, PolicyBot's word for it where a repo has one. Kept for app builds before `review`. */
  reviewDecision: string | null;
  /** GitHub's raw merge state, which lags a conflict. Kept for app builds before `merge`; read `merge`. */
  mergeState: string;
  mergeDetails?: MergeDetails;
  changeRequesters?: string[];
  hasUnverifiedCommits?: boolean;
  /** Whether GitHub would merge it now, as a row says it (`mergeOf`). */
  merge: MergeState;
  /** The review decision, as a row says it. */
  review: ReviewState;
  mergeMethod: string | null;
  policy: Policy | null;
  reviewers: Reviewer[];
  /** Paths Jai has marked viewed on GitHub. A file changed since then is not among them. */
  viewedFiles: string[];
  labels: { name: string; color: string }[];
  checks: Check[];
  comments: { nodes: Comment[] };
  reviews: {
    nodes: {
      id: string;
      /** GitHub's number for it, as `#pullrequestreview-…` names it. Absent in a detail stored before it was read. */
      databaseId?: number | null;
      author: Author | null;
      state: string;
      body: string;
      submittedAt: string | null;
      commit?: { oid: string } | null;
    }[];
  };
  /** Posted threads and their posted comments. What the viewer has not sent yet is in `pendingReview`. */
  reviewThreads: {
    nodes: {
      id: string;
      isResolved: boolean;
      isOutdated: boolean;
      viewerCanResolve: boolean;
      viewerCanUnresolve: boolean;
      path: string;
      line: number | null;
      diffSide: string;
      comments: { nodes: Comment[] };
    }[];
  };
  /** The review the viewer has started on GitHub and not sent, which only they can see; null without one. */
  pendingReview: PendingReview | null;
}

export interface PendingReview {
  id: string;
  body: string;
  comments: PendingComment[];
}

export interface PendingComment {
  id: string;
  path: string;
  /** Null where GitHub has none: a comment on a whole file, or on a line the diff no longer has. */
  line: number | null;
  /** The side of the thread that holds it; `RIGHT` when that thread was not read. */
  side: "LEFT" | "RIGHT";
  body: string;
  createdAt: string;
  outdated: boolean;
  /** The posted thread it replies to; null for a comment that starts a thread. */
  thread: string | null;
  /** On the whole file, not a line. */
  file: boolean;
}

interface CommonStatus {
  author: string | null;
  checks: ChecksSummary;
  review: ReviewState;
  merge: MergeState;
  /** Jai's own latest review that counts (`jaiReview`), its state lowercased. */
  jaiReview: string | null;
  jaiReviewedAt: string | null;
  /** A draft PR. Absent on a row stored before it was kept: read as not known. */
  draft?: boolean;
  /** Latest submitted review timestamp across reviews; null when no review has been submitted. */
  latestReviewAt?: string | null;
  /** Count of distinct reviewers whose latest review is APPROVED on the current head commit. */
  approvalsOnHead?: number;
  /** On a bot's PR with someone behind it (`rowPeopleOf`): the detail's `requestedBy`. Absent on any other. */
  requestedBy?: RequestedBy;
  /** With `requestedBy`, where Linear delegated the ticket to an agent: its name and picture there. */
  agent?: RowAgent;
  /** Present when the viewer has a standing `CHANGES_REQUESTED` review on an open PR. */
  changeRequest?: ChangeRequestInfo;
}

/**
 * What a list row shows, in the vocabulary the app already has for PRs (`CodingThread.PullRequest`). Each list carries
 * what is true of it alone: a due time on the review list, a merge time on a merged row.
 */
export type RowStatus = CommonStatus &
  /**
   * `requestedAt`: when review was last asked of Jai himself (null when only a team was asked). `reviewDueAt`: one
   * working day from when he could first see it (`reviewDueAt`); null without an SLA.
   */
  (
    | { list: "review"; requestedAt: string | null; reviewDueAt: string | null }
    | { list: "reviewed" }
    | { list: "mine" }
    | { list: "merged"; mergedAt: string | null }
  );

/** A row of `GET /prs`. */
export type OpenRowStatus = Extract<RowStatus, { list: OpenList }>;

export interface PullRequest {
  repo: RepoFullName;
  number: number;
  title: string;
  head: Sha;
  /** Changes with the diff: the head, or the branch it is compared with. A base that only moves on leaves it alone. */
  revision: Revision;
  /** Changes with the detail. A check finishing does not move `updatedAt`, so the checks' overall state is in it. */
  version: string;
  updatedAt: string;
  /** Null when it belongs on none of the lists, and then it has no status. */
  status: OpenRowStatus | null;
  detail: Detail;
  /** The ticket keys its title, branch and description name, before Linear is asked (`readPullRequests` asks). */
  ticketKeys: TicketKeys;
  /** The tickets its row shows (`rowTickets`), including unresolved title keys. */
  tickets: Ticket[];
  /** The first of `tickets`, for an app older than them; null without one. */
  ticket: Ticket | null;
  /** When review was last asked of the user, for alerts (`alerts.ts`). */
  requestedAt: string | null;
  /** What `.policy.yml`'s people decided (`peopleOf`): with it, a checks-only read (`readChecks`) keeps the review. */
  people: PeopleDecision | null;
}

/**
 * The version a detail is kept under: the PR's version and a hash of what the detail says, because GitHub does not move
 * `updatedAt` for everything, resolving a thread among them.
 */
export async function detailVersionOf(
  pr: Pick<PullRequest, "version" | "detail">,
): Promise<string> {
  const hash = await crypto.subtle.digest(
    "SHA-256",
    new TextEncoder().encode(JSON.stringify(pr.detail)),
  );
  const digest = Array.from(new Uint8Array(hash).slice(0, 8), (byte) =>
    byte.toString(16).padStart(2, "0"),
  ).join("");
  return `${pr.version}.${digest}`;
}

interface LatestReview {
  author: { login: string; avatarUrl?: string } | null;
  state: string;
  submittedAt: string | null;
  commit?: { oid: string } | null;
}

interface MergeDetails {
  mergeable: string;
  reviewDecision: string | null;
  checks: { name: string; state: "failure" | "pending" | "missing" }[];
  queue: "queued" | "required" | null;
  branchRules: (
    | "signedCommits"
    | "linearHistory"
    | "upToDate"
    | "resolvedConversations"
    | "other"
  )[];
}

interface MergeEvidence {
  isInMergeQueue?: boolean;
  isMergeQueueEnabled?: boolean;
  potentialMergeCommit?: { statusCheckRollup: Rollup | null } | null;
  mergeBase?: {
    refUpdateRule: {
      requiredStatusCheckContexts: string[] | null;
      requiresSignatures: boolean;
      requiresLinearHistory: boolean;
      requiresConversationResolution: boolean;
    } | null;
    branchProtectionRule: {
      requiresStatusChecks: boolean;
      requiresStrictStatusChecks: boolean;
      requiresDeployments: boolean;
      lockBranch: boolean;
    } | null;
    rules: {
      nodes: ({
        type: string;
        parameters: {
          requiredStatusChecks?: { context: string }[];
          strictRequiredStatusChecksPolicy?: boolean;
          requiredReviewThreadResolution?: boolean;
        } | null;
      } | null)[];
    } | null;
  } | null;
}

interface Node extends MergeEvidence, Pick<PeopleNode, "peopleComments" | "committers"> {
  id: string;
  number: number;
  title: string;
  body: string;
  url: string;
  state: string;
  isDraft: boolean;
  headRefOid: string;
  headRefName: string;
  baseRefName: string;
  createdAt: string;
  updatedAt: string;
  additions: number;
  deletions: number;
  changedFiles: number;
  reviewDecision: string | null;
  mergeable: string;
  mergeStateStatus: string;
  viewerDidAuthor: boolean;
  author: (Author & { __typename: string; name?: string | null }) | null;
  repository: { nameWithOwner: string; viewerDefaultMergeMethod: string | null };
  assignees?: { nodes: { login: string; name?: string | null; avatarUrl?: string | null }[] };
  /** The last commits' messages, for a co-author trailer naming who asked a bot for the PR. */
  trailers?: { nodes: { commit: { message: string; signature?: { isValid: boolean } | null } }[] };
  reviewRequests: {
    nodes: {
      requestedReviewer: {
        login?: string;
        avatarUrl?: string;
        name?: string;
        slug?: string;
      } | null;
    }[];
  };
  requestEvents: { nodes: RequestEvent[] };
  files: { nodes: { path: string; viewerViewedState: string }[] } | null;
  latestReviews: { nodes: LatestReview[] };
  latestOpinionatedReviews?: { nodes: (Pick<LatestReview, "author" | "state"> | null)[] } | null;
  labels: { nodes: { name: string; color: string }[] };
  /** On its own, as search reads it: GitHub answers a different `state` when `contexts` is asked for beside it. */
  overall: { nodes: { commit: { statusCheckRollup: { state: string } | null } }[] };
  commits: { nodes: { commit: { statusCheckRollup: Rollup | null } }[] };
  comments: { nodes: FromGitHub<Comment>[] };
  reviews: { nodes: FromGitHub<Detail["reviews"]["nodes"][number]>[] };
  reviewThreads: { nodes: ThreadNode[] };
  /** The viewer's review not yet sent (`VIEWER_FIELDS`); absent when the owner's own read did not answer. */
  pendingReviews?: { nodes: PendingReviewNode[] };
  /** The threads as the owner sees them, where another token read `reviewThreads` (`withViewer`). */
  viewerThreads?: ViewerThread[];
}

/** A thread as GitHub answers it: a comment's `state` is `PENDING` until its review is sent. */
type ThreadNode = Omit<Detail["reviewThreads"]["nodes"][number], "comments"> & {
  comments: { nodes: (FromGitHub<Comment> & { state?: string })[] };
};

/** A comment or review as GitHub answers it: its number is `fullDatabaseId`, a BigInt that GraphQL sends as a string. */
type FromGitHub<Node extends { databaseId?: number | null }> = Omit<Node, "databaseId"> & {
  fullDatabaseId?: string | null;
};

/**
 * The detail's `databaseId` from GitHub's `fullDatabaseId`: a number, as the app reads it. Left out when GitHub sends
 * none, or one a JSON number can't hold exactly (GitHub's are far below 2^53).
 */
function numbered<Node extends { fullDatabaseId?: string | null }>(
  node: Node,
): Omit<Node, "fullDatabaseId"> & { databaseId?: number } {
  const { fullDatabaseId, ...rest } = node;
  const number = /^[1-9][0-9]*$/.test(fullDatabaseId ?? "") ? Number(fullDatabaseId) : Number.NaN;
  return Number.isSafeInteger(number) ? { ...rest, databaseId: number } : rest;
}

interface PendingReviewNode {
  id: string;
  body: string;
  comments: {
    nodes: {
      id: string;
      path: string;
      line: number | null;
      outdated: boolean;
      subjectType?: string;
      body: string;
      createdAt: string;
    }[];
  };
}

/** What the owner's read says of a thread: its side, and which of its comments are sent. */
interface ViewerThread {
  id: string;
  viewerCanResolve: boolean;
  viewerCanUnresolve: boolean;
  diffSide?: string;
  comments?: { nodes: { id: string; state?: string }[] };
}

const PAGE_SIZE = 50;
const OPEN = "is:pr is:open archived:false draft:false sort:updated-desc";
/**
 * The searches name the owner (`githubLogin`), never `@me`: with `GITHUB_READ_TOKEN` set, `@me` is the read token's user.
 */
const searchesOf = (login: string) => [
  `${OPEN} user-review-requested:${login}`,
  `${OPEN} author:${login}`,
];
const reviewedSearchOf = (login: string) => `${OPEN} reviewed-by:${login}`;
const SEARCH_QUERY = `query($q: String!, $n: Int!, $after: String) {
  search(query: $q, type: ISSUE, first: $n, after: $after) {
    pageInfo { hasNextPage endCursor }
    nodes { ... on PullRequest { number updatedAt author { __typename } repository { nameWithOwner }
      commits(last: 1) { nodes { commit { statusCheckRollup { state } } } } } }
  }
}`;
const AUTHOR = "author { login ... on Actor { avatarUrl(size: 80) } }";
/**
 * `fullDatabaseId` is GitHub's number in a link to the comment (`#discussion_r…`, `#issuecomment-…`): jai/prhub#218.
 * Not `databaseId`: GitHub deprecates it on review comments and reviews, and its 32 bits are short of today's numbers.
 */
const COMMENT = `id fullDatabaseId ${AUTHOR} body createdAt`;
const MERGE_RULE_FIELDS = `isInMergeQueue isMergeQueueEnabled
  mergeBase: baseRef {
    refUpdateRule {
      requiredStatusCheckContexts requiresSignatures requiresLinearHistory requiresConversationResolution
    }
    branchProtectionRule { requiresStatusChecks requiresStrictStatusChecks requiresDeployments lockBranch }
    rules(first: 50) { nodes { type parameters {
      ... on RequiredStatusChecksParameters {
        requiredStatusChecks { context }
        strictRequiredStatusChecksPolicy
      }
      ... on PullRequestParameters { requiredReviewThreadResolution }
    } } }
  }`;
const FIELDS = `fragment Fields on PullRequest {
  id number title body state isDraft url headRefOid headRefName baseRefName createdAt updatedAt additions deletions
  changedFiles
  reviewDecision mergeable mergeStateStatus
  ${MERGE_RULE_FIELDS}
  author { __typename login avatarUrl(size: 80) ... on User { name } }
  repository { nameWithOwner }
  assignees(first: 5) { nodes { login name avatarUrl(size: 80) } }
  trailers: commits(last: 20) { nodes { commit { message signature { isValid } } } }
  reviewRequests(first: 20) { nodes { requestedReviewer {
    ... on User { login avatarUrl(size: 80) }
    ... on Team { name slug avatarUrl(size: 80) }
  } } }
  latestReviews(first: 50) { nodes { ${AUTHOR} state submittedAt commit { oid } } }
  latestOpinionatedReviews(last: 50, writersOnly: true) { nodes { author { login } state } }
  requestEvents: timelineItems(itemTypes: [REVIEW_REQUESTED_EVENT], last: 20) { nodes {
    ... on ReviewRequestedEvent { createdAt requestedReviewer { ... on User { login } } }
  } }
  overall: commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }
  comments(first: 100) { nodes { ${COMMENT} } }
  reviews(last: 50) { nodes { id fullDatabaseId ${AUTHOR} state body submittedAt commit { oid } } }
  reviewThreads(last: 100) {
    nodes {
      id isResolved isOutdated path line diffSide
      comments(first: 30) { nodes { ${COMMENT} state } }
    }
  }
  ${PEOPLE_FIELDS}
}`;

/**
 * What only the owner's own token can answer: these fields are about whoever the token is. A review not yet sent is
 * visible to its author alone, so it and its comments are read here. Where one query spreads both fragments, GitHub
 * merges their selections: `reviewThreads` and its `comments` take the same arguments as in `FIELDS`.
 */
const VIEWER_FIELDS = `fragment Viewer on PullRequest {
  viewerDidAuthor
  repository { viewerDefaultMergeMethod }
  files(first: 100) { nodes { path viewerViewedState } }
  pendingReviews: reviews(states: [PENDING], first: 1) { nodes {
    id body
    comments(first: 100) { nodes { id path line outdated subjectType body createdAt } }
  } }
  reviewThreads(last: 100) {
    nodes { id viewerCanResolve viewerCanUnresolve diffSide comments(first: 30) { nodes { id state } } }
  }
}`;

/** A PR's checks. Inline, not in a fragment: only GitHub knows which are required, and it asks for the PR's number. */
export function contextsOf(number: number, includeMergeCommit = false): string {
  const required = `isRequired(pullRequestNumber: ${number})`;
  const rollup = `statusCheckRollup { contexts(first: 100) {
    pageInfo { hasNextPage }
    nodes {
      __typename
      ... on CheckRun { name status conclusion detailsUrl startedAt ${required}
        checkSuite { workflowRun { workflow { name } } } }
      ... on StatusContext { context state description targetUrl ${required} }
    }
  } }`;
  return `commits(last: 1) { nodes { commit { ${rollup} } } }
    ${includeMergeCommit ? `potentialMergeCommit { ${rollup} }` : ""}`;
}

/**
 * The token reads go with: the read App's installation token for this env's reads (`GITHUB_READ_AS`, `read-app.ts`),
 * else the second account's (`GITHUB_READ_TOKEN`). Null when there is neither, and always on the hosted Worker.
 */
export function readToken(env: Env): string | null {
  return readerOf(env)?.token ?? null;
}

/** `readToken`, and the key its calls' backoff is held under. */
function readerOf(env: Env): { token: string; key: string } | null {
  if (isSet(env.SIGNED_IN_USER_ID)) {
    return null;
  }
  if (env.GITHUB_READ_AS) {
    return env.GITHUB_READ_AS;
  }
  return isSet(env.GITHUB_READ_TOKEN) ? { token: env.GITHUB_READ_TOKEN, key: "self:read" } : null;
}

/**
 * Org and team membership: GitHub hides private members and secret teams from an account outside the org, and answers
 * it 404, which would read as "not a member". The owner's token, who is in the org, asks.
 */
const MEMBERSHIP_PATH = /^\/orgs\/[^/]+\/(?:members|teams\/[^/]+\/memberships)\//;

/**
 * Whether a call only reads, and asks nothing the read token's account may not see: a GET other than a membership
 * check, or a GraphQL query with no mutation and no `viewer` field in it. Only such a call may go with the read token;
 * everything else goes as the owner.
 */
export function readsAsAnyone(path: string, init: RequestInit): boolean {
  const method = (init.method ?? "GET").toUpperCase();
  if (method === "GET") {
    return !MEMBERSHIP_PATH.test(path);
  }
  if (method !== "POST" || path !== "/graphql" || typeof init.body !== "string") {
    return false;
  }
  let parsed: { query?: unknown } | null = null;
  try {
    parsed = JSON.parse(init.body) as { query?: unknown } | null;
  } catch {
    return false;
  }
  const query = parsed?.query;
  return typeof query === "string" && !/\bmutation\b/.test(query) && !/\bviewer/.test(query);
}

/**
 * Every GitHub call. On the hosted Worker a 401 refreshes the person's token once (`renewAfterUnauthorized`) and the
 * call goes again with the new one; a self-hosted Worker's token is the operator's to replace. Each answer's rate-limit
 * headers are kept (`rate-limit.ts`): while GitHub asks a token to wait, its calls answer 429 without going, and a
 * background run (`GITHUB_RATE` set) also stops when the token's hour runs low.
 */
async function github(
  path: string,
  env: Env,
  accept: string,
  init: RequestInit = {},
): Promise<Response> {
  const reader = readsAsAnyone(path, init) ? readerOf(env) : null;
  const key = isSet(env.SIGNED_IN_USER_ID)
    ? `user:${env.SIGNED_IN_USER_ID}`
    : (reader?.key ?? "self");
  const started = Date.now();
  const held = heldBackoff(key, started);
  if (held && stops(held, started, env.GITHUB_RATE !== undefined)) {
    return waitAnswer(held.until, started);
  }
  const send = async (token: string) => {
    const response = await fetch(`https://api.github.com${path}`, {
      ...init,
      headers: {
        ...(init.headers as Record<string, string> | undefined),
        Accept: accept,
        Authorization: `Bearer ${token}`,
        "User-Agent": "pr-viewer",
      },
    });
    if (env.GITHUB_CALLS) {
      env.GITHUB_CALLS.count += 1;
    }
    const now = Date.now();
    const reserve = gitHubReserveOf(limitsOf(env));
    if (env.GITHUB_RATE) {
      observe(env.GITHUB_RATE, response, now, reserve);
    }
    holdBackoff(key, backoffOf(response, now, reserve));
    return response;
  };
  const response = await send(reader?.token ?? env.GITHUB_TOKEN);
  if (response.status !== 401 || !isSet(env.SIGNED_IN_USER_ID)) {
    return response;
  }
  const renewed = await renewAfterUnauthorized(env);
  return renewed ? send(renewed) : response;
}

export function sendToGitHub(
  method: string,
  path: string,
  body: object,
  env: Env,
): Promise<Response> {
  return github(path, env, "application/vnd.github+json", { method, body: JSON.stringify(body) });
}

export function postToGitHub(path: string, body: object, env: Env): Promise<Response> {
  return sendToGitHub("POST", path, body, env);
}

/**
 * One arbitrary GitHub REST or GraphQL request as the owner's configured token (or the read token for non-viewer
 * read-only queries), redirects not followed. Used by Ask's `github_api` tool.
 */
export function requestGitHub(
  method: "GET" | "POST" | "PUT" | "PATCH" | "DELETE",
  path: string,
  body: unknown,
  env: Env,
): Promise<Response> {
  const hasBody = method !== "GET" && body !== undefined;
  return github(path, env, "application/vnd.github+json", {
    method,
    redirect: "manual",
    signal: AbortSignal.timeout(60_000),
    headers: {
      "X-GitHub-Api-Version": "2022-11-28",
      ...(hasBody ? { "Content-Type": "application/json" } : {}),
    },
    ...(hasBody ? { body: JSON.stringify(body) } : {}),
  });
}

/**
 * A file's text at a commit or branch; with an empty `ref`, on the default branch. With `etag`, GitHub answers 304 when
 * the file is unchanged, and a 304 costs nothing of the token's hour.
 */
export function fetchFile(
  repo: string,
  path: string,
  ref: string,
  env: Env,
  etag?: string,
): Promise<Response> {
  const encoded = path.split("/").map(encodeURIComponent).join("/");
  return github(
    `/repos/${repo}/contents/${encoded}${ref ? `?ref=${ref}` : ""}`,
    env,
    "application/vnd.github.raw+json",
    etag ? { headers: { "If-None-Match": etag } } : {},
  );
}

/** With `etag`, a conditional GET: 304 when nothing changed, free of the token's hour. */
export function getFromGitHub(path: string, env: Env, etag?: string): Promise<Response> {
  return github(
    path,
    env,
    "application/vnd.github+json",
    etag ? { headers: { "If-None-Match": etag } } : {},
  );
}

/** Incremental unified diff between two commits on `repo` (`compare/{base}...{head}`). */
export function fetchCompareDiff(
  repo: string,
  baseSha: string,
  headSha: string,
  env: Env,
): Promise<Response> {
  return github(
    `/repos/${repo}/compare/${encodeURIComponent(baseSha)}...${encodeURIComponent(headSha)}`,
    env,
    "application/vnd.github.diff",
  );
}

/** A PR GitHub has no answer for is a null in the data and a NOT_FOUND here. Anything else fails the whole read. */
export function postGraphql(query: string, variables: object, env: Env): Promise<Response> {
  return github("/graphql", env, "application/json", {
    method: "POST",
    body: JSON.stringify({ query, variables }),
  });
}

/**
 * GitHub answered a GraphQL call with errors: a refusal arrives as a 200 that says why. `words` are GitHub's own, one
 * sentence per error, and empty when it gave none.
 */
export class GraphqlRefusal extends Error {
  readonly type: string | null;
  readonly words: string;

  constructor(errors: { type?: string; message?: string }[], failure: { type?: string } | null) {
    super(`GitHub GraphQL failed: ${failure?.type ?? "no data"}`);
    this.name = "GraphqlRefusal";
    this.type = failure?.type ?? errors[0]?.type ?? null;
    this.words = errors
      .map((error) => error.message)
      .filter((message): message is string => typeof message === "string" && message !== "")
      .join(" ");
  }
}

interface GraphqlReadError {
  type?: string;
  message?: string;
  path?: (string | number)[];
}

export async function graphql<Data>(
  query: string,
  variables: object,
  env: Env,
  toleratesError?: (error: GraphqlReadError) => boolean,
): Promise<Data> {
  const response = await postGraphql(query, variables, env);
  if (!response.ok) {
    throw new Error(`GitHub GraphQL answered ${response.status}`);
  }
  const body = (await response.json()) as {
    data?: Data;
    errors?: GraphqlReadError[];
  };
  const failure = body.errors?.find(
    (error) => error.type !== "NOT_FOUND" && !toleratesError?.(error),
  );
  if (!body.data || failure) {
    throw new GraphqlRefusal(body.errors ?? [], failure ?? null);
  }
  return body.data;
}

const DECISIONS = ["APPROVED", "CHANGES_REQUESTED", "DISMISSED"];

/**
 * Jai's review as a row reports it: a change request that still stands, else his latest. `latestReviews` won't do alone:
 * GitHub leaves out anyone asked to review again, and lists a comment over the change request it does not lift.
 */
export function jaiReview(
  node: {
    latestReviews: Node["latestReviews"];
    reviews?: { nodes: (LatestReview & { author: Author | null })[] };
  },
  login: string,
): LatestReview | undefined {
  const own = (node.reviews?.nodes ?? []).filter(
    (review) => review.author?.login === login && review.state !== "PENDING",
  );
  const standing = own.findLast((review) => DECISIONS.includes(review.state));
  if (standing?.state === "CHANGES_REQUESTED") {
    return standing;
  }
  return (
    node.latestReviews.nodes.find(
      (review) => review.author?.login === login && review.state !== "PENDING",
    ) ?? own.at(-1)
  );
}

/** GitHub's own state of a PR, as the phone draws it. */
export function detailState(node: { state: string; isDraft: boolean }): Detail["state"] {
  if (node.state === "MERGED") return "merged";
  if (node.state === "CLOSED") return "closed";
  return node.isDraft ? "draft" : "open";
}

/** Additional ownership context resolved after Linear ticket lookup. */
export interface ListClassificationOptions {
  ownedViaTicket?: boolean;
  seededFromAssignedTicket?: boolean;
}

/** Which of Jai's lists a PR belongs on, or null when it belongs on none. `wasAsked`: it is on his review list now. */
export function listOf(
  node: {
    state: string;
    isDraft: boolean;
    author: { __typename: string; login: string } | null;
    reviewRequests: Node["reviewRequests"];
    latestReviews: Node["latestReviews"];
  },
  login: string,
  wasAsked = false,
  options: ListClassificationOptions = {},
): OpenList | null {
  if (node.state !== "OPEN") {
    return null;
  }
  const loginLower = login.toLowerCase();
  const isGitHubBot = node.author?.__typename === "Bot";
  const isDirectAuthor = !isGitHubBot && node.author?.login.toLowerCase() === loginLower;
  const ownedViaTicket = options.ownedViaTicket === true;
  if (node.isDraft) {
    if (ownedViaTicket || (isDirectAuthor && options.seededFromAssignedTicket === true)) {
      return "mine";
    }
    return null;
  }
  if (isGitHubBot && !ownedViaTicket) {
    return null;
  }
  if (
    node.reviewRequests.nodes.some(
      (request) => request.requestedReviewer?.login?.toLowerCase() === loginLower,
    )
  ) {
    return "review";
  }
  if (isDirectAuthor || ownedViaTicket) {
    return "mine";
  }
  return wasAsked && jaiReview(node, login) ? "reviewed" : null;
}

const POLICY_BOT = /^policy-b[io]t: /;
const POLICY_STATES: Record<string, PolicyState> = {
  SUCCESS: "approved",
  PENDING: "pending",
  EXPECTED: "pending",
  FAILURE: "disapproved",
};
const POLICY_DECISIONS: Record<PolicyState, string | null> = {
  approved: "APPROVED",
  pending: "REVIEW_REQUIRED",
  disapproved: "CHANGES_REQUESTED",
  unknown: null,
};

function isPolicyBot(context: Context): boolean {
  return POLICY_BOT.test(context.context ?? "");
}

/** PolicyBot's verdict on the head. It is the authority: GitHub's review decision can't see its rules. */
export function policyOf(contexts: Context[]): Policy | null {
  const status = contexts.find(isPolicyBot);
  return status
    ? {
        state: POLICY_STATES[status.state ?? ""] ?? "unknown",
        description: status.description ?? null,
        url: status.targetUrl ?? null,
        required: status.isRequired ?? false,
      }
    : null;
}

/**
 * GitHub's decision where no PolicyBot answered, and PolicyBot's word for it where one did. A change request is the
 * exception: PolicyBot can pass while GitHub still holds the merge for one.
 */
export function reviewDecisionOf(
  policy: Policy | null,
  decision: string | null,
  people: PeopleDecision | null = null,
): string | null {
  if (decision === "CHANGES_REQUESTED") return decision;
  // Where `.policy.yml` could be read, its people decide; PolicyBot's word also carries its conditions (checks).
  return people ?? (policy && POLICY_DECISIONS[policy.state]) ?? decision;
}

/**
 * Each check once. GitHub lists a check again for every workflow run on the commit, one per PR event, and the latest run
 * counts. One that hasn't started is the newest. The same name in two workflows is two checks.
 */
export function latestChecks(contexts: Context[]): Context[] {
  const latest = new Map<string, Context>();
  for (const context of contexts) {
    const workflow = context.checkSuite?.workflowRun?.workflow.name ?? "";
    const key = `${workflow}\n${context.name ?? context.context ?? "check"}`;
    const seen = latest.get(key);
    if (!seen || (context.startedAt ?? "\uffff") >= (seen.startedAt ?? "\uffff")) {
      latest.set(key, context);
    }
  }
  return [...latest.values()];
}

/**
 * What a PR's checks say about merging it, which is only what its required checks say. PolicyBot is the review, not a
 * check.
 */
export function requiredChecks(contexts: Context[]): string | null {
  const required = contexts.filter((one) => one.isRequired && !isPolicyBot(one));
  const states = latestChecks(required).map((context) => checkOf(context).state);
  if (states.includes("failure")) {
    return "FAILURE";
  }
  if (states.includes("pending")) {
    return "PENDING";
  }
  return states.length > 0 ? "SUCCESS" : null;
}

export function reviewersOf(node: Pick<Node, "reviewRequests" | "latestReviews">): Reviewer[] {
  const requested = node.reviewRequests.nodes.flatMap(({ requestedReviewer: reviewer }) => {
    if (reviewer?.login) {
      return [{ login: reviewer.login, avatarUrl: reviewer.avatarUrl ?? null, state: "REQUESTED" }];
    }
    const teamName = reviewer?.name ?? reviewer?.slug;
    if (!teamName) {
      return [];
    }
    return [
      {
        login: teamName,
        avatarUrl: reviewer?.avatarUrl ?? null,
        state: "REQUESTED",
        ...(reviewer?.slug ? { teamSlug: reviewer.slug } : {}),
      },
    ];
  });
  const waitedOn = new Set(
    requested.filter((reviewer) => !reviewer.teamSlug).map((reviewer) => reviewer.login),
  );
  const reviewed = node.latestReviews.nodes.flatMap(({ author, state }) =>
    author && !waitedOn.has(author.login) && state !== "PENDING"
      ? [{ login: author.login, avatarUrl: author.avatarUrl ?? null, state }]
      : [],
  );
  return [...reviewed, ...requested];
}

/** The two shapes GitHub reports a check in, as one. */
export function checkOf(context: Context): Check {
  const outcome = context.conclusion ?? context.state ?? null;
  const isRunning = context.__typename === "CheckRun" && context.status !== "COMPLETED";
  const state: CheckState =
    isRunning || outcome === "PENDING" || outcome === "EXPECTED"
      ? "pending"
      : outcome === "SUCCESS"
        ? "success"
        : ["NEUTRAL", "SKIPPED"].includes(outcome ?? "")
          ? "skipped"
          : // Cancelled means nothing unless GitHub is waiting on it, and then the merge is held like any failure.
            ["CANCELLED", "STALE"].includes(outcome ?? "") && !context.isRequired
            ? "skipped"
            : "failure";
  return {
    name: context.name ?? context.context ?? "check",
    state,
    url: context.detailsUrl ?? context.targetUrl ?? null,
    required: context.isRequired ?? false,
    workflow: context.checkSuite?.workflowRun?.workflow.name ?? null,
  };
}

const CHECKS: Record<string, ChecksSummary> = {
  SUCCESS: "passing",
  FAILURE: "failing",
  ERROR: "failing",
  PENDING: "pending",
  EXPECTED: "pending",
};
const REVIEWS: Record<string, ReviewState> = {
  APPROVED: "approved",
  CHANGES_REQUESTED: "changes_requested",
  REVIEW_REQUIRED: "required",
};
const MERGES: Record<string, MergeState> = {
  CLEAN: "clean",
  HAS_HOOKS: "clean",
  BEHIND: "behind",
  BLOCKED: "blocked",
  DRAFT: "blocked",
  DIRTY: "conflicting",
  UNSTABLE: "unstable",
};

/** A PR that conflicts is one whatever GitHub's merge state has got to, and it can lag. */
export function mergeOf(mergeable: string | null, mergeState: string): MergeState {
  return mergeable === "CONFLICTING" ? "conflicting" : (MERGES[mergeState] ?? "unknown");
}

/** The one reading of what GitHub says of a PR's checks and review: PolicyBot's word over GitHub's, its status no check. */
export function verdictOf(
  node: {
    reviewDecision: string | null;
    overall: Node["overall"];
    commits: {
      nodes: {
        commit: {
          statusCheckRollup: { contexts: { nodes: Context[] } } | null;
        };
      }[];
    };
  },
  people: PeopleDecision | null = null,
): {
  checks: ChecksSummary;
  review: ReviewState;
  decision: string | null;
  policy: Policy | null;
  overall: string | null;
  contexts: Context[];
} {
  const overall = node.overall.nodes[0]?.commit.statusCheckRollup?.state ?? null;
  const contexts = node.commits.nodes[0]?.commit.statusCheckRollup?.contexts.nodes ?? [];
  const policy = policyOf(contexts);
  const decision = reviewDecisionOf(policy, node.reviewDecision, people);
  return {
    checks: CHECKS[requiredChecks(contexts) ?? ""] ?? "none",
    review: REVIEWS[decision ?? ""] ?? "none",
    decision,
    policy,
    overall,
    contexts,
  };
}

/** A row's status on one of the open lists; the request and due times are kept on the review list alone. */
export function rowStatus(
  list: OpenList,
  author: string | null,
  checks: ChecksSummary,
  review: ReviewState,
  merge: MergeState,
  mine?: LatestReview,
  reviewDueAt: string | null = null,
  requestedAt: string | null = null,
): OpenRowStatus {
  const common = {
    author,
    checks,
    review,
    merge,
    jaiReview: mine?.state.toLowerCase() ?? null,
    jaiReviewedAt: mine?.submittedAt ?? null,
  };
  return list === "review" ? { list, ...common, requestedAt, reviewDueAt } : { list, ...common };
}

export interface RequestEvent {
  createdAt?: string;
  requestedReviewer?: { login?: string } | null;
}

/** When review was last asked of `login`, or null when only a team was asked. */
export function reviewRequestedAt(events: RequestEvent[], login: string): string | null {
  return (
    events
      .filter((event) => sameLogin(event.requestedReviewer?.login, login) && event.createdAt)
      .map((event) => event.createdAt as string)
      .sort()
      .at(-1) ?? null
  );
}

/**
 * A review SLA's working week: hours are local, `offsetHours` from UTC all year, weekdays 0 (Sunday) to 6. Argus's SLA
 * (`ReviewSLADeadline`) is one local working day, and the day starts when the reviewer can first see the request, so one
 * sent at night or at the weekend gets the whole next working day.
 */
export interface ReviewWeek {
  offsetHours: number;
  startHour: number;
  endHour: number;
  weekdays: number[];
}

/**
 * The week from `REVIEW_SLA_UTC_OFFSET_HOURS` (`7`), `REVIEW_SLA_HOURS` (`9-18`) and `REVIEW_SLA_WEEKDAYS` (`1,2,3,4,5`).
 * Null, so no row has a due time, when any is unset or makes no sense.
 */
export function reviewWeek(
  env: Pick<Env, "REVIEW_SLA_UTC_OFFSET_HOURS" | "REVIEW_SLA_HOURS" | "REVIEW_SLA_WEEKDAYS">,
): ReviewWeek | null {
  const {
    REVIEW_SLA_UTC_OFFSET_HOURS: offset,
    REVIEW_SLA_HOURS: hours,
    REVIEW_SLA_WEEKDAYS: days,
  } = env;
  if (!isSet(offset) || !isSet(hours) || !isSet(days)) return null;
  const offsetHours = Number(offset);
  const span = /^\s*(\d{1,2})\s*-\s*(\d{1,2})\s*$/.exec(hours);
  const weekdays = days.split(",").map((day) => Number(day.trim()));
  if (!Number.isFinite(offsetHours) || Math.abs(offsetHours) > 14 || !span) return null;
  const [startHour, endHour] = [Number(span[1]), Number(span[2])];
  const isDay = (day: number) => Number.isInteger(day) && day >= 0 && day <= 6;
  if (startHour >= endHour || endHour > 24 || weekdays.length === 0 || !weekdays.every(isDay))
    return null;
  return { offsetHours, startHour, endHour, weekdays };
}

export function reviewDueAt(requestedAt: string | null, week: ReviewWeek | null): string | null {
  if (!requestedAt || !week) return null;
  const offset = week.offsetHours * 3_600_000;
  const day = 86_400_000;
  const isWorkday = (local: Date) => week.weekdays.includes(local.getUTCDay());
  let local = new Date(Date.parse(requestedAt) + offset);
  const hour = local.getUTCHours() + local.getUTCMinutes() / 60;
  if (!isWorkday(local) || hour < week.startHour || hour >= week.endHour) {
    const midnight = Date.UTC(local.getUTCFullYear(), local.getUTCMonth(), local.getUTCDate());
    let open = midnight + week.startHour * 3_600_000 + (hour >= week.startHour ? day : 0);
    while (!isWorkday(new Date(open))) open += day;
    local = new Date(open);
  }
  let due = local.getTime() + day;
  while (!isWorkday(new Date(due))) due += day;
  return new Date(due - offset).toISOString().replace(".000Z", "Z");
}

/** What a check run or a commit status can move on a PR: its checks, PolicyBot's status among them, its merge state. */
export interface ChecksNode extends MergeEvidence {
  headRefOid: string;
  updatedAt: string;
  reviewDecision: string | null;
  mergeable: string;
  mergeStateStatus: string;
  overall: Node["overall"];
  commits: Node["commits"];
}

/** A PR's checks as its row and its detail say them, and the version they make (`PullRequest.version`). */
export interface ChecksRead {
  version: string;
  checks: ChecksSummary;
  review: ReviewState;
  merge: MergeState;
  detail: Pick<
    Detail,
    "reviewDecision" | "mergeState" | "mergeDetails" | "merge" | "review" | "policy" | "checks"
  >;
}

// A new or unknown rule may block merging until we can account for it explicitly.
const EXPLAINED_OR_NON_MERGE_RULES = new Set([
  "BRANCH_NAME_PATTERN",
  "CREATION",
  "DELETION",
  "MERGE_QUEUE",
  "NON_FAST_FORWARD",
  "PULL_REQUEST",
  "REQUIRED_LINEAR_HISTORY",
  "REQUIRED_REVIEW_THREAD_RESOLUTION",
  "REQUIRED_SIGNATURES",
  "REQUIRED_STATUS_CHECKS",
  "TAG_NAME_PATTERN",
]);

function mergeDetailsOf(node: ChecksNode): MergeDetails {
  const protection = node.mergeBase?.refUpdateRule;
  const classic = node.mergeBase?.branchProtectionRule;
  const rules = node.mergeBase?.rules?.nodes ?? [];
  const checkRules = rules.flatMap((rule) =>
    rule?.type === "REQUIRED_STATUS_CHECKS" && rule.parameters ? [rule.parameters] : [],
  );
  const branchRules: MergeDetails["branchRules"] = [];
  if (
    protection?.requiresSignatures ||
    rules.some((rule) => rule?.type === "REQUIRED_SIGNATURES")
  ) {
    branchRules.push("signedCommits");
  }
  if (
    protection?.requiresLinearHistory ||
    rules.some((rule) => rule?.type === "REQUIRED_LINEAR_HISTORY")
  ) {
    branchRules.push("linearHistory");
  }
  if (
    (classic?.requiresStatusChecks && classic.requiresStrictStatusChecks) ||
    checkRules.some(
      (rule) => rule.strictRequiredStatusChecksPolicy && rule.requiredStatusChecks?.length,
    )
  ) {
    branchRules.push("upToDate");
  }
  if (
    protection?.requiresConversationResolution ||
    rules.some(
      (rule) =>
        rule?.type === "REQUIRED_REVIEW_THREAD_RESOLUTION" ||
        (rule?.type === "PULL_REQUEST" && rule.parameters?.requiredReviewThreadResolution),
    )
  ) {
    branchRules.push("resolvedConversations");
  }
  if (
    classic?.requiresDeployments ||
    classic?.lockBranch ||
    rules.some((rule) => rule && !EXPLAINED_OR_NON_MERGE_RULES.has(rule.type))
  ) {
    branchRules.push("other");
  }
  return {
    mergeable: node.mergeable,
    reviewDecision: node.reviewDecision,
    checks: blockingChecksOf(node, [
      ...(protection?.requiredStatusCheckContexts ?? []),
      ...checkRules.flatMap(
        (rule) => rule.requiredStatusChecks?.map((check) => check.context) ?? [],
      ),
    ]),
    queue: node.isInMergeQueue
      ? "queued"
      : node.isMergeQueueEnabled || rules.some((rule) => rule?.type === "MERGE_QUEUE")
        ? "required"
        : null,
    branchRules,
  };
}

function blockingChecksOf(node: ChecksNode, requiredNames: string[]): MergeDetails["checks"] {
  // Prefer the test merge result for a check there. Head-only checks are still reported.
  const head = node.commits.nodes[0]?.commit.statusCheckRollup;
  const testMerge = node.potentialMergeCommit?.statusCheckRollup;
  const nameOf = (context: Context) => context.name ?? context.context;
  const keyOf = (context: Context) => [context.__typename, nameOf(context)].join("\n");
  const testContexts = testMerge?.contexts.nodes ?? [];
  const testKeys = new Set(testContexts.map(keyOf));
  const contexts = [
    ...(head?.contexts.nodes ?? []).filter((context) => !testKeys.has(keyOf(context))),
    ...testContexts,
  ];
  const blockers = new Map<string, MergeDetails["checks"][number]["state"]>();
  // A commit status and a check run can share a name. GitHub requires both to pass.
  for (const kind of ["CheckRun", "StatusContext"]) {
    for (const context of latestChecks(contexts.filter((check) => check.__typename === kind))) {
      if (!context.isRequired) continue;
      const { name, state } = checkOf(context);
      if (state === "failure" || (state === "pending" && !blockers.has(name))) {
        blockers.set(name, context.state === "EXPECTED" ? "missing" : state);
      }
    }
  }
  // An absent context is evidence only when GitHub returned the entire list (or there is no rollup at all).
  if (
    (head === null || head?.contexts.pageInfo?.hasNextPage === false) &&
    (!testMerge || testMerge.contexts.pageInfo?.hasNextPage === false)
  ) {
    const reported = new Set(contexts.map(nameOf));
    for (const name of requiredNames) {
      if (!reported.has(name)) blockers.set(name, "missing");
    }
  }
  return [...blockers].map(([name, state]) => ({ name, state }));
}

/** The one reading of a PR's checks, for a full read (`pullRequest`) and a checks-only one (`readChecks`) alike. */
export function checksRead(node: ChecksNode, people: PeopleDecision | null): ChecksRead {
  const { checks, review, decision, policy, overall, contexts } = verdictOf(node, people);
  const merge = mergeOf(node.mergeable, node.mergeStateStatus);
  return {
    version: `${node.updatedAt}.${overall ?? "NONE"}`,
    checks,
    review,
    merge,
    detail: {
      reviewDecision: decision,
      mergeState: node.mergeStateStatus,
      mergeDetails: mergeDetailsOf(node),
      merge,
      review,
      policy,
      checks: latestChecks(contexts)
        .filter((context) => !isPolicyBot(context))
        .map(checkOf),
    },
  };
}

/** Latest submitted review timestamp and distinct current APPROVED reviews targeting the head commit. */
export function reviewActivityOf(node: {
  headRefOid?: string | null;
  latestReviews?: { nodes: LatestReview[] };
  reviews?: { nodes: { submittedAt: string | null }[] };
}): { latestReviewAt: string | null; approvalsOnHead: number } {
  let latestReviewAt: string | null = null;
  const noteTime = (submittedAt: string | null | undefined) => {
    if (submittedAt && (latestReviewAt === null || submittedAt > latestReviewAt)) {
      latestReviewAt = submittedAt;
    }
  };
  for (const review of node.reviews?.nodes ?? []) {
    noteTime(review.submittedAt);
  }
  const head = node.headRefOid?.trim() ?? "";
  const approvedLogins = new Set<string>();
  for (const review of node.latestReviews?.nodes ?? []) {
    noteTime(review.submittedAt);
    const login = review.author?.login?.trim().toLowerCase();
    if (head !== "" && login && review.state === "APPROVED" && review.commit?.oid === head) {
      approvedLogins.add(login);
    }
  }
  return { latestReviewAt, approvalsOnHead: approvedLogins.size };
}

function openRowStatusOf(
  node: Node,
  list: OpenList | null,
  login: string,
  checks: ChecksSummary,
  review: ReviewState,
  merge: MergeState,
  week: ReviewWeek | null,
  requestedAt: string | null,
  changeRequest: ChangeRequestInfo | null,
): OpenRowStatus | null {
  if (!list) {
    return null;
  }
  const activity = reviewActivityOf(node);
  return {
    ...rowStatus(
      list,
      node.author?.login ?? null,
      checks,
      review,
      merge,
      jaiReview(node, login),
      reviewDueAt(requestedAt, week),
      requestedAt,
    ),
    draft: node.isDraft,
    latestReviewAt: activity.latestReviewAt,
    approvalsOnHead: activity.approvalsOnHead,
    ...(changeRequest ? { changeRequest } : {}),
  };
}

/** A PR read from GitHub, as the index stores it and the phone shows it. Rows and the detail share one verdict. */
export function pullRequest(
  node: Node,
  login: string,
  wasAsked: boolean,
  week: ReviewWeek | null,
  people: PeopleDecision | null,
  bots: ReadonlySet<string> = new Set(),
  options: ListClassificationOptions = {},
): PullRequest {
  const { version, checks, review, merge, detail: verdict } = checksRead(node, people);
  const list = listOf(node, login, wasAsked, options);
  const requestedAt = reviewRequestedAt(node.requestEvents.nodes, login);
  const head = shaOf(node.headRefOid);
  const ticketKeys = ticketKeysOf(node.title, node.headRefName, node.body);
  const authorIsBot = isBotAuthor(node.author, bots);
  const changeRequest = changeRequestInfoOf(node, login, head);
  return {
    repo: repoOf(node.repository.nameWithOwner),
    number: node.number,
    title: node.title,
    head,
    revision: revisionOf(head, node.baseRefName),
    version,
    updatedAt: node.updatedAt,
    people,
    status: openRowStatusOf(
      node,
      list,
      login,
      checks,
      review,
      merge,
      week,
      requestedAt,
      changeRequest,
    ),
    requestedAt,
    ticketKeys,
    tickets: [],
    ticket: null,
    detail: {
      id: node.id,
      url: node.url,
      state: detailState(node),
      head: node.headRefOid,
      base: node.baseRefName,
      headBranch: node.headRefName,
      createdAt: node.createdAt,
      author: node.author,
      isAuthor: node.viewerDidAuthor,
      authorIsBot,
      requestedBy: authorIsBot ? requestedByOf(node, bots) : null,
      tickets: resolvedTickets(ticketKeys, new Map()),
      body: node.body,
      additions: node.additions,
      deletions: node.deletions,
      changedFiles: node.changedFiles,
      reviewDecision: verdict.reviewDecision,
      mergeState: verdict.mergeState,
      mergeDetails: verdict.mergeDetails,
      changeRequesters: node.latestOpinionatedReviews?.nodes.flatMap((review) =>
        review?.state === "CHANGES_REQUESTED" && review.author ? [review.author.login] : [],
      ),
      ...(node.trailers?.nodes.some(
        ({ commit }) => commit.signature === null || commit.signature?.isValid === false,
      )
        ? { hasUnverifiedCommits: true }
        : {}),
      merge,
      review,
      mergeMethod: node.repository.viewerDefaultMergeMethod,
      policy: verdict.policy,
      reviewers: reviewersOf(node),
      viewedFiles: (node.files?.nodes ?? [])
        .filter((file) => file.viewerViewedState === "VIEWED")
        .map((file) => file.path),
      labels: node.labels.nodes,
      checks: verdict.checks,
      // GraphQL may answer `null` for a node the token can't read: left out, so the rest is still read.
      comments: { nodes: node.comments.nodes.filter((comment) => comment != null).map(numbered) },
      reviews: {
        nodes: node.reviews.nodes.filter((review) => review.state !== "PENDING").map(numbered),
      },
      reviewThreads: postedThreads(node.reviewThreads.nodes),
      pendingReview: pendingReviewOf(
        node.pendingReviews?.nodes[0] ?? null,
        node.viewerThreads ?? node.reviewThreads.nodes,
      ),
    },
  };
}

/**
 * The threads everyone can see, with the comments everyone can see. A thread the viewer started in a review not yet
 * sent is left out, and so is their unsent reply to a posted thread: both are in the detail's `pendingReview`.
 */
function postedThreads(threads: ThreadNode[]): Detail["reviewThreads"] {
  return {
    nodes: threads.flatMap((thread) => {
      const posted = thread.comments.nodes.filter((comment) => comment.state !== "PENDING");
      if (posted.length === 0 && thread.comments.nodes.length > 0) {
        return [];
      }
      const comments = posted.map(({ state: _state, ...comment }) => numbered(comment));
      return [{ ...thread, comments: { nodes: comments } }];
    }),
  };
}

/**
 * The viewer's unsent review as the detail says it. GitHub puts a comment's side on its thread alone, so each comment
 * is looked up in the threads the owner's token read; a thread with a posted comment is one the comment replies to.
 */
function pendingReviewOf(
  review: PendingReviewNode | null,
  threads: Pick<ViewerThread, "id" | "diffSide" | "comments">[],
): PendingReview | null {
  if (!review) {
    return null;
  }
  const holders = new Map(
    threads.flatMap((thread) =>
      (thread.comments?.nodes ?? []).map((comment) => [comment.id, thread] as const),
    ),
  );
  return {
    id: review.id,
    body: review.body,
    comments: review.comments.nodes.map((comment) => {
      const thread = holders.get(comment.id);
      const isReply = thread?.comments?.nodes.some((one) => one.state !== "PENDING") ?? false;
      return {
        id: comment.id,
        path: comment.path,
        line: comment.line ?? null,
        side: thread?.diffSide === "LEFT" ? "LEFT" : "RIGHT",
        body: comment.body,
        createdAt: comment.createdAt,
        outdated: comment.outdated,
        thread: thread && isReply ? thread.id : null,
        file: comment.subjectType === "FILE",
      };
    }),
  };
}

interface SearchPage {
  search: {
    pageInfo: { hasNextPage: boolean; endCursor: string | null };
    nodes: {
      number: number;
      updatedAt: string;
      author: { __typename: string } | null;
      repository: { nameWithOwner: string };
      commits: { nodes: { commit: { statusCheckRollup: { state: string } | null } }[] };
    }[];
  };
}

async function search(q: string, env: Env): Promise<Listing[]> {
  const found: Listing[] = [];
  let after: string | null = null;
  do {
    const page: SearchPage = await graphql<SearchPage>(
      SEARCH_QUERY,
      { q, n: PAGE_SIZE, after },
      env,
    );
    for (const node of page.search.nodes) {
      if (node.author?.__typename !== "Bot") {
        const repo = repoOf(node.repository.nameWithOwner);
        const id = prId(repo, node.number);
        const rollup = node.commits.nodes[0]?.commit.statusCheckRollup?.state ?? "NONE";
        found.push({
          id,
          repo,
          number: node.number,
          version: `${node.updatedAt}.${rollup}`,
          reviewedOnly: false,
        });
      }
    }
    after = page.search.pageInfo.hasNextPage ? page.search.pageInfo.endCursor : null;
  } while (after !== null);
  return found;
}

/**
 * Every open PR on a list, by every page: a short answer would read as PRs that have gone. Jai has reviewed far more
 * than his list holds, so what only that search found counts for the rows already held. With the read App, each
 * installation searches, and the owner's token searches the owners none of them did (`searchGroups`).
 */
export async function searchListings(env: Env): Promise<Map<PrId, Listing>> {
  const login = await githubLogin(env);
  const groups = (await searchGroups(env)).map(({ env: reader, exclude }) => ({
    env: reader,
    items: [exclude ? ` ${exclude}` : ""],
  }));
  const answers = await eachGroup(groups, ([suffix], reader) =>
    Promise.all([
      Promise.all(searchesOf(login).map((q) => search(`${q}${suffix}`, reader))),
      search(`${reviewedSearchOf(login)}${suffix}`, reader),
    ]),
  );
  const found = new Map<PrId, Listing>();
  for (const [, reviewed] of answers) {
    for (const listing of reviewed) {
      found.set(listing.id, { ...listing, reviewedOnly: true });
    }
  }
  for (const [listed] of answers) {
    for (const listing of listed.flat()) {
      found.set(listing.id, listing);
    }
  }
  return found;
}

export const PROBE_BATCH_SIZE = 25;

interface ProbeNode {
  number: number;
  state: string;
  isDraft: boolean;
  updatedAt: string;
  repository: { nameWithOwner: string };
  commits: { nodes: { commit: { statusCheckRollup: { state: string } | null } }[] };
}

/** Result of probing candidate PR refs on GitHub for open state, draft flag, and rollup version. */
export interface ProbedListings {
  open: Map<PrId, Listing>;
  closed: Set<PrId>;
}

/**
 * Probes candidate PR refs (such as those attached to the viewer's open assigned Linear tickets) in batched GraphQL
 * queries grouped by `readGroups`. Only `OPEN` PRs enter `open` (including drafts and bot-authored PRs); `CLOSED`,
 * `MERGED`, and `NOT_FOUND` refs are returned in `closed` so the caller can drop them from its seed cache.
 */
export async function probeListings(refs: PullRequestRef[], env: Env): Promise<ProbedListings> {
  const unique = [...new Map(refs.map((ref) => [ref.id.toLowerCase(), ref])).values()];
  if (unique.length === 0) {
    return { open: new Map(), closed: new Set() };
  }
  const groups = await readGroups(env, unique, (ref) => repoParts(ref.repo).owner);
  const answers = await eachGroup(groups, probeOwnedListings);
  const open = new Map<PrId, Listing>();
  const closed = new Set<PrId>();
  for (const answer of answers) {
    for (const [id, listing] of answer.open) {
      open.set(id, listing);
    }
    for (const id of answer.closed) {
      closed.add(id);
    }
  }
  return { open, closed };
}

async function probeOwnedListings(refs: PullRequestRef[], env: Env): Promise<ProbedListings> {
  const open = new Map<PrId, Listing>();
  const closed = new Set<PrId>();
  for (let start = 0; start < refs.length; start += PROBE_BATCH_SIZE) {
    const batch = refs.slice(start, start + PROBE_BATCH_SIZE);
    const fields = batch.map((ref, index) => {
      const { owner, name } = repoParts(ref.repo);
      return `p${index}: repository(owner: ${JSON.stringify(owner)}, name: ${JSON.stringify(name)}) {
        pullRequest(number: ${ref.number}) {
          number state isDraft updatedAt repository { nameWithOwner }
          commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }
        } }`;
    });
    const response = await postGraphql(`query { ${fields.join("\n")} }`, {}, env);
    if (!response.ok) {
      throw new Error(`GitHub GraphQL answered ${response.status}`);
    }
    const body = (await response.json()) as {
      data?: Record<string, { pullRequest: ProbeNode | null } | null> | null;
      errors?: { type?: string; path?: (string | number)[] }[];
    };
    const failed = new Set<string>();
    for (const error of body.errors ?? []) {
      const alias = error.path?.[0];
      if (typeof alias !== "string") {
        throw new Error(`GitHub GraphQL failed: ${error.type ?? "no path"}`);
      }
      if (error.type !== "NOT_FOUND") {
        failed.add(alias);
      }
    }
    if (!body.data) {
      throw new Error("GitHub GraphQL failed: no data");
    }
    for (let index = 0; index < batch.length; index += 1) {
      const ref = batch[index]!;
      const alias = `p${index}`;
      if (failed.has(alias)) {
        continue;
      }
      const node = body.data[alias]?.pullRequest;
      if (!node || node.state !== "OPEN") {
        closed.add(ref.id);
        continue;
      }
      const repo = repoOf(node.repository.nameWithOwner);
      const id = prId(repo, node.number);
      const rollup = node.commits.nodes[0]?.commit.statusCheckRollup?.state ?? "NONE";
      open.set(id, {
        id,
        repo,
        number: node.number,
        version: `${node.updatedAt}.${rollup}`,
        reviewedOnly: false,
        isDraft: node.isDraft,
      });
    }
  }
  return { open, closed };
}

/** The PRs named, by `id`, with everything the phone shows. A PR GitHub has no answer for maps to null. */
/** Merged PRs, newest merge first: GitHub's search, read only when Jai asks for them. Jai's own, or ones he reviewed. */
export const MERGED_LIMIT = 50;
const MERGED_QUERY = `query($q: String!, $n: Int!) {
  search(query: $q, type: ISSUE, first: $n) {
    nodes { ... on PullRequest { number title headRefOid baseRefName updatedAt mergedAt additions deletions changedFiles
      author { login } repository { nameWithOwner } } }
  }
}`;

interface MergedNode {
  number: number;
  title: string;
  headRefOid: string;
  baseRefName: string;
  updatedAt: string;
  mergedAt: string | null;
  additions: number;
  deletions: number;
  changedFiles: number;
  author: { login: string } | null;
  repository: { nameWithOwner: string };
}

/** A row of `GET /prs/merged`. */
export interface MergedRow {
  repo: RepoFullName;
  number: number;
  title: string;
  head: Sha;
  revision: Revision;
  diff: "ready" | "too_large";
  detail: string;
  keyLines: null;
  status: Extract<RowStatus, { list: "merged" }>;
}

/** A merged PR as a PRs-tab row. Its diff and detail load when it opens, as for any PR named by a link. */
export function mergedRow(node: MergedNode): MergedRow {
  const tooLarge = node.changedFiles > 300 || node.additions + node.deletions > 20_000;
  const head = shaOf(node.headRefOid);
  return {
    repo: repoOf(node.repository.nameWithOwner),
    number: node.number,
    title: node.title,
    head,
    revision: revisionOf(head, node.baseRefName),
    diff: tooLarge ? "too_large" : "ready",
    detail: `${node.updatedAt}.MERGED`,
    keyLines: null,
    status: {
      list: "merged",
      author: node.author?.login ?? null,
      checks: "none",
      review: "none",
      merge: "unknown",
      jaiReview: null,
      jaiReviewedAt: null,
      mergedAt: node.mergedAt,
    },
  };
}

export const MERGED_SEARCHES = {
  mine: (login: string) => `is:pr is:merged author:${login} archived:false sort:updated-desc`,
  reviewed: (login: string) =>
    `is:pr is:merged reviewed-by:${login} -author:${login} archived:false sort:updated-desc`,
} as const;

export async function mergedPullRequests(
  env: Env,
  kind: keyof typeof MERGED_SEARCHES = "mine",
): Promise<MergedRow[]> {
  const q = MERGED_SEARCHES[kind](await githubLogin(env));
  const data = await graphql<{ search: { nodes: (MergedNode | Record<string, never>)[] } }>(
    MERGED_QUERY,
    { q, n: MERGED_LIMIT },
    env,
  );
  return data.search.nodes
    .filter((node): node is MergedNode => "number" in node)
    .map(mergedRow)
    .sort((a, b) => (b.status.mergedAt ?? "").localeCompare(a.status.mergedAt ?? ""));
}

type Nodes = Record<string, { pullRequest: Node | null } | null>;
type ViewerNode = Pick<Node, "viewerDidAuthor" | "files" | "pendingReviews"> & {
  repository: { viewerDefaultMergeMethod: string | null };
  reviewThreads: { nodes: ViewerThread[] };
};

function prQuery(
  refs: PullRequestRef[],
  fields: (ref: PullRequestRef) => string,
  fragments: string,
): string {
  const parts = refs.map((ref, index) => {
    const { owner, name } = repoParts(ref.repo);
    return `p${index}: repository(owner: ${JSON.stringify(owner)}, name: ${JSON.stringify(name)}) {
      pullRequest(number: ${ref.number}) { ${fields(ref)} } }`;
  });
  return `query { ${parts.join("\n")} } ${fragments}`;
}

/** Permission to read branch restrictions varies with the token. Keep the rest of the PR if GitHub withholds them. */
function optionalMergeField({ type, path }: GraphqlReadError): boolean {
  return (
    type === "FORBIDDEN" &&
    path?.[1] === "pullRequest" &&
    (path[2] === "mergeBase" ||
      path[2] === "potentialMergeCommit" ||
      path[2] === "latestOpinionatedReviews")
  );
}

/**
 * The PRs' nodes in one query, as the owner. With a read token, everything but the viewer's fields is read with it, and
 * those alone, a cheaper query (no checks, people or words but the unsent review's), as the owner.
 */
async function readNodes(refs: PullRequestRef[], env: Env): Promise<Nodes> {
  const shared = (ref: PullRequestRef) => `...Fields ${contextsOf(ref.number, true)}`;
  if (!readToken(env)) {
    return graphql<Nodes>(
      prQuery(refs, (ref) => `${shared(ref)} ...Viewer`, `${FIELDS} ${VIEWER_FIELDS}`),
      {},
      env,
      optionalMergeField,
    );
  }
  const [data, viewer] = await Promise.all([
    graphql<Nodes>(prQuery(refs, shared, FIELDS), {}, env, optionalMergeField),
    graphql<Record<string, { pullRequest: ViewerNode | null } | null>>(
      prQuery(refs, () => "...Viewer", VIEWER_FIELDS),
      {},
      env,
    ),
  ]);
  return Object.fromEntries(
    Object.entries(data).map(([alias, answer]) => {
      const node = answer?.pullRequest;
      return [
        alias,
        node ? { pullRequest: withViewer(node, viewer[alias]?.pullRequest ?? null) } : answer,
      ];
    }),
  );
}

/**
 * A node read with the read token, with the owner's own fields put in; none known reads as the owner seeing nothing.
 * The read token's account does not see the owner's unsent review, so that and the threads it is placed by
 * (`viewerThreads`) are the owner's answer.
 */
export function withViewer(node: Node, viewer: ViewerNode | null): Node {
  const threads = new Map((viewer?.reviewThreads.nodes ?? []).map((thread) => [thread.id, thread]));
  return {
    ...node,
    viewerDidAuthor: viewer?.viewerDidAuthor ?? false,
    repository: {
      ...node.repository,
      viewerDefaultMergeMethod: viewer?.repository.viewerDefaultMergeMethod ?? null,
    },
    files: viewer?.files ?? null,
    pendingReviews: viewer?.pendingReviews,
    viewerThreads: viewer?.reviewThreads.nodes ?? [],
    reviewThreads: {
      nodes: node.reviewThreads.nodes.map((thread) => ({
        ...thread,
        viewerCanResolve: threads.get(thread.id)?.viewerCanResolve ?? false,
        viewerCanUnresolve: threads.get(thread.id)?.viewerCanUnresolve ?? false,
      })),
    },
  };
}

/** The PRs of each owner are read with the env `readGroups` gives them, so the read App's tokens read what they can. */
async function readByOwner<Answer>(
  refs: PullRequestRef[],
  env: Env,
  read: (refs: PullRequestRef[], env: Env) => Promise<Map<PrId, Answer>>,
): Promise<Map<PrId, Answer>> {
  const groups = await readGroups(env, refs, (ref) => repoParts(ref.repo).owner);
  if (groups.length === 1 && groups[0]?.env === env) {
    return read(refs, env);
  }
  const answers = await eachGroup(groups, read);
  return new Map(answers.flatMap((answer) => [...answer]));
}

/** Viewer Linear ownership context passed into `readPullRequests` for bot-authored ticket PR attribution. */
export interface PullRequestOwnershipContext {
  viewerLinearName?: string | null;
  seededTicketKeys?: ReadonlyMap<string, readonly string[]>;
}

function withSeededTicketKeys(keys: TicketKeys, seeded: readonly string[]): TicketKeys {
  if (seeded.length === 0) {
    return keys;
  }
  const existing = new Set(allKeys(keys).map((key) => key.toUpperCase()));
  const extra: string[] = [];
  for (const raw of seeded) {
    const key = raw.toUpperCase();
    if (!existing.has(key)) {
      existing.add(key);
      extra.push(key);
    }
  }
  return extra.length > 0 ? { ...keys, body: [...keys.body, ...extra] } : keys;
}

/** `lookUp` asks Linear about ticket keys: the index passes its cache (`cachedTickets`). */
export function readPullRequests(
  refs: PullRequestRef[],
  env: Env,
  asked: ReadonlySet<string> = new Set(),
  lookUp: (keys: string[]) => Promise<Map<string, Ticket>> = (keys) => lookUpTickets(keys, env),
  cache?: GitHubCache,
  ownership: PullRequestOwnershipContext = {},
): Promise<Map<PrId, PullRequest | null>> {
  return readByOwner(refs, env, (owned, reader) =>
    readOwnedPullRequests(owned, reader, asked, lookUp, cache, ownership),
  );
}

async function readOwnedPullRequests(
  refs: PullRequestRef[],
  env: Env,
  asked: ReadonlySet<string>,
  lookUp: (keys: string[]) => Promise<Map<string, Ticket>>,
  cache?: GitHubCache,
  ownership: PullRequestOwnershipContext = {},
): Promise<Map<PrId, PullRequest | null>> {
  const [data, login] = await Promise.all([readNodes(refs, env), githubLogin(env)]);
  const week = reviewWeek(env);
  const bots = botAuthorsOf(env);
  const people = await Promise.all(
    refs.map((ref, index) => {
      const node = data[`p${index}`]?.pullRequest;
      return node ? peopleOf(ref.repo, node, env, cache).catch(() => null) : null;
    }),
  );
  const nodes = refs.map((_ref, index) => data[`p${index}`]?.pullRequest ?? null);
  const read = refs.map((ref, index) => {
    const node = nodes[index];
    if (!node) {
      return null;
    }
    const pr = pullRequest(node, login, asked.has(ref.id), week, people[index] ?? null, bots);
    const seeded =
      ownership.seededTicketKeys?.get(ref.id) ??
      ownership.seededTicketKeys?.get(ref.id.toLowerCase()) ??
      [];
    pr.ticketKeys = withSeededTicketKeys(pr.ticketKeys, seeded);
    return pr;
  });
  const keys = [...new Set(read.flatMap((pr) => (pr ? allKeys(pr.ticketKeys) : [])))];
  const issues = keys.length > 0 ? await lookUp(keys) : new Map<string, Ticket>();
  for (let index = 0; index < read.length; index += 1) {
    const pr = read[index];
    const node = nodes[index];
    const ref = refs[index]!;
    if (pr && node) {
      const primary = primaryTickets(pr.ticketKeys, issues);
      pr.detail = withTicketOwner(
        {
          ...pr.detail,
          tickets: resolvedTickets(pr.ticketKeys, issues),
        },
        primary,
      );
      const seeded =
        ownership.seededTicketKeys?.get(ref.id) ??
        ownership.seededTicketKeys?.get(ref.id.toLowerCase()) ??
        [];
      const ownedViaTicket = isBotOwnedByViewer(
        pr.detail,
        login,
        ownership.viewerLinearName ?? null,
      );
      const list = listOf(node, login, asked.has(ref.id), {
        ownedViaTicket,
        seededFromAssignedTicket: seeded.length > 0,
      });
      const checks = pr.status?.checks ?? checksRead(node, pr.people).checks;
      const baseStatus = openRowStatusOf(
        node,
        list,
        login,
        checks,
        pr.detail.review,
        pr.detail.merge,
        week,
        pr.requestedAt,
        changeRequestInfoOf(node, login, pr.head),
      );
      pr.status = baseStatus && { ...baseStatus, ...rowPeopleOf(pr.detail, primary) };
      pr.tickets = rowTickets(pr.ticketKeys, issues);
      pr.ticket = pr.tickets[0] ?? null;
    }
  }
  return new Map(refs.map((ref, index) => [ref.id, read[index] ?? null]));
}

const CHECKS_FIELDS = `headRefOid updatedAt reviewDecision mergeable mergeStateStatus
  ${MERGE_RULE_FIELDS}
  overall: commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }`;

/**
 * Only the checks of the PRs named (`ChecksNode`), all in one query: what a check suite or a status can change. GitHub
 * prices it at one point for dozens of PRs, where a full read (`readPullRequests`) costs a point per PR and the
 * `.policy.yml` and membership REST calls besides. A PR GitHub has no answer for maps to null; one it refused (SAML,
 * say) maps to `"error"`, and the rest are still read. Throws only when the whole query failed.
 */
export function readChecks(
  refs: PullRequestRef[],
  env: Env,
): Promise<Map<PrId, ChecksNode | null | "error">> {
  return readByOwner(refs, env, readOwnedChecks);
}

async function readOwnedChecks(
  refs: PullRequestRef[],
  env: Env,
): Promise<Map<PrId, ChecksNode | null | "error">> {
  const fields = refs.map((ref, index) => {
    const { owner, name } = repoParts(ref.repo);
    return `p${index}: repository(owner: ${JSON.stringify(owner)}, name: ${JSON.stringify(name)}) {
      pullRequest(number: ${ref.number}) { ${CHECKS_FIELDS} ${contextsOf(ref.number, true)} } }`;
  });
  const response = await postGraphql(`query { ${fields.join("\n")} }`, {}, env);
  if (!response.ok) {
    throw new Error(`GitHub GraphQL answered ${response.status}`);
  }
  const body = (await response.json()) as {
    data?: Record<string, { pullRequest: ChecksNode | null } | null> | null;
    errors?: { type?: string; path?: (string | number)[] }[];
  };
  const failed = new Set<string>();
  for (const error of body.errors ?? []) {
    const alias = error.path?.[0];
    if (typeof alias !== "string") {
      throw new Error(`GitHub GraphQL failed: ${error.type ?? "no path"}`);
    }
    if (error.type !== "NOT_FOUND" && !optionalMergeField(error)) {
      failed.add(alias);
    }
  }
  if (!body.data) {
    throw new Error("GitHub GraphQL failed: no data");
  }
  const data = body.data;
  return new Map(
    refs.map((ref, index) => [
      ref.id,
      failed.has(`p${index}`) ? ("error" as const) : (data[`p${index}`]?.pullRequest ?? null),
    ]),
  );
}

/** One repository's open PR branch graph, read across ALL open PRs in the repo (not just the user's slice). */
export interface RepoOpenPullRequests {
  defaultBranch: string | null;
  pullRequests: OpenPullRequestBranch[];
}

const REPO_OPEN_PRS_PAGE_SIZE = 100;
/** Cap pagination per repo at 500 open PRs so huge public repos never exhaust the token's hour. */
const MAX_REPO_OPEN_PRS_PAGES = 5;
const REPO_OPEN_PRS_BATCH = 10;

const REPO_OPEN_PRS_NEXT_PAGE_QUERY = `query($owner: String!, $name: String!, $after: String) {
  repository(owner: $owner, name: $name) {
    pullRequests(states: [OPEN], first: ${REPO_OPEN_PRS_PAGE_SIZE}, after: $after, orderBy: { field: CREATED_AT, direction: ASC }) {
      pageInfo { hasNextPage endCursor }
      nodes { number headRefName baseRefName isCrossRepository }
    }
  }
}`;

interface RepoOpenPrsConnection {
  pageInfo: { hasNextPage: boolean; endCursor: string | null };
  nodes: (OpenPullRequestBranch | null)[];
}

interface RepoOpenPrsNode {
  defaultBranchRef: { name: string } | null;
  pullRequests: RepoOpenPrsConnection;
}

/** Batched GraphQL query for the first page of open PR branches across one owner's repositories. */
export function repoOpenPullRequestsQuery(repos: RepoFullName[]): string {
  const parts = repos.map((repo, index) => {
    const { owner, name } = repoParts(repo);
    return `r${index}: repository(owner: ${JSON.stringify(owner)}, name: ${JSON.stringify(name)}) {
      defaultBranchRef { name }
      pullRequests(states: [OPEN], first: ${REPO_OPEN_PRS_PAGE_SIZE}, orderBy: { field: CREATED_AT, direction: ASC }) {
        pageInfo { hasNextPage endCursor }
        nodes { number headRefName baseRefName isCrossRepository }
      }
    }`;
  });
  return `query { ${parts.join("\n")} }`;
}

/**
 * Fetches all open PR branch pairs (`headRefName`, `baseRefName`) for each repository.
 *
 * Uses `readGroups` so read App tokens / `GITHUB_READ_TOKEN` cover every org they can. One repo failing (SAML,
 * deleted, forbidden) is skipped without failing the remaining repos.
 */
export async function readRepoOpenPullRequests(
  repos: RepoFullName[],
  env: Env,
): Promise<Map<RepoFullName, RepoOpenPullRequests>> {
  const unique = [...new Map(repos.map((repo) => [repo.toLowerCase(), repo])).values()];
  if (unique.length === 0) {
    return new Map();
  }
  const groups = await readGroups(env, unique, (repo) => repoParts(repo).owner);
  const answers = await eachGroup(groups, readOwnedRepoOpenPullRequests);
  return new Map(answers.flatMap((answer) => [...answer]));
}

async function readOwnedRepoOpenPullRequests(
  repos: RepoFullName[],
  env: Env,
): Promise<Map<RepoFullName, RepoOpenPullRequests>> {
  const result = new Map<RepoFullName, RepoOpenPullRequests>();
  for (let start = 0; start < repos.length; start += REPO_OPEN_PRS_BATCH) {
    const batch = repos.slice(start, start + REPO_OPEN_PRS_BATCH);
    const response = await postGraphql(repoOpenPullRequestsQuery(batch), {}, env);
    if (!response.ok) {
      throw new Error(`GitHub GraphQL answered ${response.status}`);
    }
    const body = (await response.json()) as {
      data?: Record<string, RepoOpenPrsNode | null> | null;
      errors?: { type?: string; path?: (string | number)[] }[];
    };
    const failed = new Set<string>();
    for (const error of body.errors ?? []) {
      const alias = error.path?.[0];
      if (typeof alias !== "string") {
        throw new Error(`GitHub GraphQL failed: ${error.type ?? "no path"}`);
      }
      failed.add(alias);
    }
    if (!body.data) {
      throw new Error("GitHub GraphQL failed: no data");
    }
    for (let index = 0; index < batch.length; index += 1) {
      const repo = batch[index]!;
      const alias = `r${index}`;
      const node = failed.has(alias) ? null : body.data[alias];
      if (!node) {
        continue;
      }
      const pullRequests: OpenPullRequestBranch[] = node.pullRequests.nodes.filter(
        (pr): pr is OpenPullRequestBranch => pr !== null,
      );
      let after = node.pullRequests.pageInfo.hasNextPage
        ? node.pullRequests.pageInfo.endCursor
        : null;
      let pages = 1;
      let complete = true;
      while (after !== null && pages < MAX_REPO_OPEN_PRS_PAGES) {
        const { owner, name } = repoParts(repo);
        try {
          const next = await graphql<{
            repository: { pullRequests: RepoOpenPrsConnection } | null;
          }>(REPO_OPEN_PRS_NEXT_PAGE_QUERY, { owner, name, after }, env);
          const connection = next.repository?.pullRequests;
          if (!connection) {
            complete = false;
            break;
          }
          pullRequests.push(
            ...connection.nodes.filter((pr): pr is OpenPullRequestBranch => pr !== null),
          );
          after = connection.pageInfo.hasNextPage ? connection.pageInfo.endCursor : null;
          pages += 1;
        } catch {
          complete = false;
          break;
        }
      }
      if (complete) {
        result.set(repo, {
          defaultBranch: node.defaultBranchRef?.name ?? null,
          pullRequests,
        });
      }
    }
  }
  return result;
}

/** A picker row for any PR, open or not (`GET /prs/{owner}/{repo}/{n}/summary`). */
export interface Summary {
  repo: RepoFullName;
  number: number;
  title: string;
  state: Detail["state"];
  author: string | null;
  updatedAt: string;
  url: string;
}

const SUMMARY_QUERY = `query($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) { pullRequest(number: $number) {
    number title state isDraft updatedAt url author { login } repository { nameWithOwner }
  } }
}`;

interface SummaryNode {
  number: number;
  title: string;
  state: string;
  isDraft: boolean;
  updatedAt: string;
  url: string;
  author: { login: string } | null;
  repository: { nameWithOwner: string };
}

export function summaryOf(node: SummaryNode): Summary {
  return {
    repo: repoOf(node.repository.nameWithOwner),
    number: node.number,
    title: node.title,
    state: detailState(node),
    author: node.author?.login ?? null,
    updatedAt: node.updatedAt,
    url: node.url,
  };
}

/** Null when GitHub has no such PR the token can see: an unknown repo, an issue's number, or one past the last. */
export async function pullRequestSummary(
  repo: RepoFullName,
  number: number,
  env: Env,
): Promise<Summary | null> {
  const { owner, name } = repoParts(repo);
  const data = await graphql<{ repository: { pullRequest: SummaryNode | null } | null }>(
    SUMMARY_QUERY,
    { owner, name, number },
    env,
  );
  const node = data.repository?.pullRequest;
  return node ? summaryOf(node) : null;
}

export function fetchDiff(repo: string, number: number, env: Env): Promise<Response> {
  return github(`/repos/${repo}/pulls/${number}`, env, "application/vnd.github.v3.diff");
}

/** The revision a PR is at now, from GitHub's REST answer; null when it can't be read. */
export function revisionFrom(pull: unknown): Revision | null {
  const { head, base } = (pull ?? {}) as { head?: { sha?: unknown }; base?: { ref?: unknown } };
  const sha = parseSha(head?.sha);
  return sha && typeof base?.ref === "string" ? revisionOf(sha, base.ref) : null;
}

/**
 * A PR's diff now, and the revision it is of. GitHub's diff carries no commit, so the revision is read just after it:
 * the same revision as the one a client asked for means the head did not move away from it while the diff was read.
 */
export async function liveDiff(
  repo: string,
  number: number,
  env: Env,
): Promise<{ response: Response; version: Revision | null }> {
  const response = await fetchDiff(repo, number, env);
  if (!response.ok && response.status !== 406) {
    return { response, version: null };
  }
  const pull = await getFromGitHub(`/repos/${repo}/pulls/${number}`, env);
  const version = pull.ok ? revisionFrom(await pull.json().catch(() => null)) : null;
  return { response, version };
}
