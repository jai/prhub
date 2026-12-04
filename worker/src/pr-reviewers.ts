/**
 * A PR's reviewers (docs/api.md, "Reviewers"): `GET /prs/{owner}/{repo}/{n}/reviewers[?q=…]` lists suggested people
 * and teams for the PR and says whether the viewer may edit reviewers, and the `reviewer_add` and `reviewer_remove`
 * writes request or un-request an individual reviewer or team.
 */
import type { Env } from "./env.ts";
import { getFromGitHub, graphql, sendToGitHub } from "./github.ts";
import { repoParts, type RepoFullName } from "./ids.ts";

const MAX_QUERY = 100;
const EDIT_PERMISSIONS = new Set(["ADMIN", "MAINTAIN", "WRITE", "TRIAGE"]);

export interface RepoReviewer {
  /** GitHub login for a person, or team slug for a team (sent to `reviewer_add` / `reviewer_remove`). */
  login: string;
  /** Profile display name for a person, or team display name for a team. */
  name: string | null;
  avatarUrl: string | null;
  team: boolean;
  /** True when this person reviewed recent PRs on this repo. */
  recent: boolean;
}

/**
 * Viewer permission and assignable users in one GraphQL call as the owner (`viewerPermission` and `viewerDidAuthor`
 * name the viewer, so this never goes as the read token's account). `assignableUsers` works with read-only repo access
 * (unlike REST `/collaborators`, which requires push) and supports server-side `query` search.
 */
const REVIEWER_CANDIDATES = `query($owner: String!, $name: String!, $number: Int!, $query: String) {
  repository(owner: $owner, name: $name) {
    viewerPermission
    assignableUsers(first: 100, query: $query) {
      nodes { login name avatarUrl(size: 80) }
    }
    pullRequest(number: $number) {
      viewerDidAuthor
      author { login }
    }
    recent: pullRequests(last: 15, states: [OPEN, MERGED]) {
      nodes {
        reviews(last: 10) { nodes { author { login } } }
      }
    }
  }
}`;

interface CandidatesGraphQL {
  repository: {
    viewerPermission: string | null;
    assignableUsers: {
      nodes: ({ login: string; name?: string | null; avatarUrl?: string | null } | null)[];
    } | null;
    pullRequest: {
      viewerDidAuthor: boolean;
      author: { login: string } | null;
    } | null;
    recent: {
      nodes: ({ reviews: { nodes: ({ author: { login: string } | null } | null)[] } } | null)[];
    } | null;
  } | null;
}

function errorAnswer(status: number, code: string, message: string): Response {
  return Response.json({ error: { code, message } }, { status });
}

function teamOf(raw: unknown): RepoReviewer | null {
  const { slug, name } = (raw ?? {}) as Record<string, unknown>;
  if (typeof slug !== "string" || slug === "") {
    return null;
  }
  return {
    login: slug,
    name: typeof name === "string" && name !== "" ? name : slug,
    avatarUrl: null,
    team: true,
    recent: false,
  };
}

/**
 * Best-effort list of repo teams (`GET /repos/{repo}/teams?per_page=100`). Returns `[]` on personal repos or tokens
 * without org-team access so suggestions never fail where teams aren't readable.
 */
async function repoTeams(repo: RepoFullName, env: Env): Promise<RepoReviewer[]> {
  try {
    const response = await getFromGitHub(`/repos/${repo}/teams?per_page=100`, env);
    if (!response.ok) {
      return [];
    }
    const listed: unknown = await response.json().catch(() => null);
    const rows = Array.isArray(listed) ? listed : [];
    return rows.map(teamOf).filter((team): team is RepoReviewer => team !== null);
  } catch {
    return [];
  }
}

function recentCountsOf(recent: CandidatesGraphQL["repository"]): Map<string, number> {
  const counts = new Map<string, number>();
  for (const pr of recent?.recent?.nodes ?? []) {
    for (const review of pr?.reviews?.nodes ?? []) {
      const login = review?.author?.login;
      if (login) {
        const key = login.toLowerCase();
        counts.set(key, (counts.get(key) ?? 0) + 1);
      }
    }
  }
  return counts;
}

function matchesQuery(candidate: RepoReviewer, query: string): boolean {
  const needle = query.toLowerCase();
  return (
    candidate.login.toLowerCase().includes(needle) ||
    (candidate.name?.toLowerCase().includes(needle) ?? false)
  );
}

/** Strips a leading `org/` prefix when a team is passed as `org/slug`. */
export function normalizeTeamSlug(reviewer: string): string {
  const slash = reviewer.indexOf("/");
  return slash >= 0 ? reviewer.slice(slash + 1) : reviewer;
}

export async function reviewersRoute(
  repo: RepoFullName,
  number: number,
  params: URLSearchParams,
  env: Env,
): Promise<Response> {
  const notFound = () => errorAnswer(404, "not_found", "no such pull request");
  const rawQuery = (params.get("q") ?? "").trim().replace(/^@/, "");
  const query = rawQuery.length > MAX_QUERY ? rawQuery.slice(0, MAX_QUERY) : rawQuery;
  const { owner, name } = repoParts(repo);

  let data: CandidatesGraphQL;
  let teams: RepoReviewer[];
  try {
    [data, teams] = await Promise.all([
      graphql<CandidatesGraphQL>(
        REVIEWER_CANDIDATES,
        { owner, name, number, query: query === "" ? null : query },
        env,
      ),
      repoTeams(repo, env),
    ]);
  } catch (error) {
    console.error("reviewers failed", error);
    return errorAnswer(502, "github_unavailable", "GitHub could not be asked");
  }

  const repository = data.repository;
  const pullRequest = repository?.pullRequest;
  if (!repository || !pullRequest) {
    return notFound();
  }

  const authorKey = pullRequest.author?.login.toLowerCase() ?? null;
  const recentCounts = recentCountsOf(repository);
  const seenUsers = new Set<string>();
  const users: RepoReviewer[] = [];
  for (const node of repository.assignableUsers?.nodes ?? []) {
    if (!node?.login) {
      continue;
    }
    const key = node.login.toLowerCase();
    if (key === authorKey || seenUsers.has(key)) {
      continue;
    }
    seenUsers.add(key);
    users.push({
      login: node.login,
      name: typeof node.name === "string" && node.name.trim() !== "" ? node.name.trim() : null,
      avatarUrl: node.avatarUrl ?? null,
      team: false,
      recent: (recentCounts.get(key) ?? 0) > 0,
    });
  }

  users.sort((one, other) => {
    const countDiff =
      (recentCounts.get(other.login.toLowerCase()) ?? 0) -
      (recentCounts.get(one.login.toLowerCase()) ?? 0);
    if (countDiff !== 0) {
      return countDiff;
    }
    return one.login.localeCompare(other.login, "en", { sensitivity: "base" });
  });

  const filteredTeams = (query === "" ? teams : teams.filter((team) => matchesQuery(team, query)))
    .slice()
    .sort((one, other) =>
      (one.name ?? one.login).localeCompare(other.name ?? other.login, "en", {
        sensitivity: "base",
      }),
    );

  const canEdit = Boolean(
    pullRequest.viewerDidAuthor || EDIT_PERMISSIONS.has(repository.viewerPermission ?? ""),
  );

  return Response.json(
    { reviewers: [...users, ...filteredTeams], canEdit },
    { headers: { "Cache-Control": "no-store" } },
  );
}

/** Requests review from a person or team on GitHub (`POST /repos/{repo}/pulls/{n}/requested_reviewers`). */
export function addReviewer(
  repo: string,
  number: number,
  reviewer: string,
  team: boolean,
  env: Env,
): Promise<Response> {
  const payload = team
    ? { team_reviewers: [normalizeTeamSlug(reviewer)] }
    : { reviewers: [reviewer] };
  return sendToGitHub("POST", `/repos/${repo}/pulls/${number}/requested_reviewers`, payload, env);
}

/** Removes a pending review request for a person or team (`DELETE /repos/{repo}/pulls/{n}/requested_reviewers`). */
export function removeReviewer(
  repo: string,
  number: number,
  reviewer: string,
  team: boolean,
  env: Env,
): Promise<Response> {
  const payload = team
    ? { team_reviewers: [normalizeTeamSlug(reviewer)] }
    : { reviewers: [reviewer] };
  return sendToGitHub("DELETE", `/repos/${repo}/pulls/${number}/requested_reviewers`, payload, env);
}
