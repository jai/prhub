/**
 * The hosted Worker's webhook routing (docs/api.md, "Webhook routing"): which installation a delivery came from, which
 * of its members it concerns, and each person's list of installations, read with their own token.
 */
import { z } from "zod";
import type { DeliveryTarget, Member } from "./installation-core.ts";
import { parseRepoFullName, parseSha, type RepoFullName } from "./ids.ts";
import type { Fetch } from "./oauth.ts";
import { parseWebhookSearchItem } from "./search-index.ts";

/** What the hosted webhook can do with one delivery. */
export type AppDelivery =
  | {
      kind: "installation";
      installationId: string;
      action: string;
      account: string | null;
      repos: string[];
      senderId: number | null;
    }
  | {
      kind: "installation_repositories";
      installationId: string;
      action: string;
      added: string[];
      removed: string[];
      senderId: number | null;
    }
  | { kind: "target"; installationId: string; target: DeliveryTarget };

const PULL_REQUEST_EVENTS = new Set([
  "pull_request",
  "pull_request_review",
  "pull_request_review_comment",
  "pull_request_review_thread",
]);

const Login = z.object({ login: z.string() }).nullish();
const RepoNames = z
  .array(z.object({ full_name: z.string() }))
  .nullish()
  .transform((repos) =>
    (repos ?? []).flatMap(({ full_name: name }) => (parseRepoFullName(name) ? [name] : [])),
  );
const Base = z.object({
  action: z.string().nullish(),
  installation: z.object({ id: z.number().int().positive(), account: Login }).nullish(),
  sender: z.object({ id: z.number().int().positive() }).nullish(),
  repository: z.object({ full_name: z.string() }).nullish(),
});
const PullRequestPayload = Base.extend({
  pull_request: z
    .object({
      number: z.number().int().positive(),
      user: Login,
      requested_reviewers: z.array(z.object({ login: z.string().nullish() }).loose()).nullish(),
    })
    .nullish(),
  issue: z
    .object({ number: z.number().int().positive(), pull_request: z.unknown(), user: Login })
    .nullish(),
  requested_reviewer: Login,
});
const InstallationPayload = Base.extend({ repositories: RepoNames });
const InstallationReposPayload = Base.extend({
  repositories_added: RepoNames,
  repositories_removed: RepoNames,
});
const CheckSuitePayload = Base.extend({ check_suite: z.object({ head_sha: z.string() }) });
const StatusPayload = Base.extend({ sha: z.string() });

/** A delivery the hosted Worker routes, or null for one it ignores (another event, or not the shape GitHub sends). */
export function parseAppDelivery(event: string | null, payload: unknown): AppDelivery | null {
  const base = Base.safeParse(payload);
  if (!event || !base.success || !base.data.installation) {
    return null;
  }
  const installationId = String(base.data.installation.id);
  const senderId = base.data.sender?.id ?? null;
  const action = base.data.action ?? "";
  if (event === "installation") {
    const parsed = InstallationPayload.safeParse(payload);
    return parsed.success
      ? {
          kind: "installation",
          installationId,
          action,
          account: base.data.installation.account?.login ?? null,
          repos: parsed.data.repositories,
          senderId,
        }
      : null;
  }
  if (event === "installation_repositories") {
    const parsed = InstallationReposPayload.safeParse(payload);
    return parsed.success
      ? {
          kind: "installation_repositories",
          installationId,
          action,
          added: parsed.data.repositories_added,
          removed: parsed.data.repositories_removed,
          senderId,
        }
      : null;
  }
  const repo = parseRepoFullName(base.data.repository?.full_name);
  if (!repo) {
    return null;
  }
  const target = targetOf(event, repo, payload);
  return target ? { kind: "target", installationId, target } : null;
}

function targetOf(event: string, repo: RepoFullName, payload: unknown): DeliveryTarget | null {
  if (event === "check_suite" || event === "status") {
    const parsed =
      event === "status" ? StatusPayload.safeParse(payload) : CheckSuitePayload.safeParse(payload);
    const raw = parsed.success
      ? "sha" in parsed.data
        ? parsed.data.sha
        : parsed.data.check_suite.head_sha
      : null;
    const sha = parseSha(raw);
    return sha ? { kind: "head", repo, sha } : null;
  }
  if (event !== "issue_comment" && !PULL_REQUEST_EVENTS.has(event)) {
    return null;
  }
  const parsed = PullRequestPayload.safeParse(payload);
  if (!parsed.success) {
    return null;
  }
  const { pull_request: pr, issue, requested_reviewer: requested } = parsed.data;
  const searchItem = parseWebhookSearchItem(event, payload) ?? undefined;
  if (event === "issue_comment") {
    return issue?.pull_request
      ? {
          kind: "pr",
          repo,
          number: issue.number,
          author: issue.user?.login ?? null,
          reviewers: [],
          ...(searchItem ? { searchItem } : {}),
        }
      : null;
  }
  if (!pr) {
    return null;
  }
  const reviewers = [
    ...(pr.requested_reviewers ?? []).map((reviewer) => reviewer.login),
    requested?.login,
  ].filter((login): login is string => typeof login === "string");
  return {
    kind: "pr",
    repo,
    number: pr.number,
    author: pr.user?.login ?? null,
    reviewers,
    ...(searchItem ? { searchItem } : {}),
  };
}

/** Pages read of each list; past them a person sees the rest through the poll. */
const MAX_PAGES = 20;
const HEADERS = {
  Accept: "application/vnd.github+json",
  "User-Agent": "pr-viewer",
  "X-GitHub-Api-Version": "2022-11-28",
};

/**
 * One installation the person reaches, as `GET /device/config` names it (docs/api.md): whose it is, its picture, and
 * whether it has every repo or a chosen few. `repo_count` is how many of a chosen few the person's own token sees.
 */
export const InstallationAccountSchema = z.object({
  account: z.string(),
  account_type: z.enum(["User", "Organization"]),
  avatar_url: z.string(),
  installation_id: z.number().int().positive(),
  repository_selection: z.enum(["all", "selected"]),
  repo_count: z.number().int().nonnegative().optional(),
  suspended: z.boolean(),
});

export type InstallationAccount = z.infer<typeof InstallationAccountSchema>;

/**
 * An installation in `GET /user/installations`. An enterprise's, or one GitHub sends without its account, is no account
 * of the person's to show.
 */
const InstallationItem = z
  .object({
    id: z.number().int().positive(),
    account: z
      .object({
        login: z.string(),
        type: z.string().nullish(),
        avatar_url: z.string().nullish(),
      })
      .loose()
      .nullish(),
    repository_selection: z.string().nullish(),
    suspended_at: z.string().nullish(),
  })
  .loose();
type ParsedInstallation = z.infer<typeof InstallationItem>;
const InstallationsPage = z.object({ installations: z.array(InstallationItem) });
const OrgsPage = z.array(z.object({ login: z.string() }).loose());

/** Mints a short-lived GitHub App JWT for checking whether a user's org already has the App installed. */
export type AppJwtMint = () => Promise<string>;

function accountOf(item: ParsedInstallation, repos: string[] | null): InstallationAccount | null {
  const parsed = InstallationAccountSchema.safeParse({
    account: item.account?.login,
    account_type: item.account?.type,
    avatar_url: item.account?.avatar_url ?? "",
    installation_id: item.id,
    repository_selection: item.repository_selection,
    ...(item.repository_selection === "selected" && repos ? { repo_count: repos.length } : {}),
    suspended: Boolean(item.suspended_at),
  });
  return parsed.success ? parsed.data : null;
}
const ReposPage = z.object({ repositories: z.array(z.object({ full_name: z.string() }).loose()) });

type PagesResult<Item> =
  | { kind: "ok"; items: Item[] }
  | { kind: "inaccessible" }
  | { kind: "transient" };

function isInaccessibleStatus(response: Response): boolean {
  if (response.status === 404 || response.status === 422) {
    return true;
  }
  return response.status === 403 && response.headers.get("x-ratelimit-remaining") !== "0";
}

async function fetchPages<Item>(
  url: string,
  token: string,
  fetcher: Fetch,
  itemsOf: (body: unknown) => Item[] | null,
): Promise<PagesResult<Item>> {
  const items: Item[] = [];
  for (let page = 1; page <= MAX_PAGES; page += 1) {
    let response: Response;
    try {
      response = await fetcher(`${url}${url.includes("?") ? "&" : "?"}per_page=100&page=${page}`, {
        headers: { ...HEADERS, Authorization: `Bearer ${token}` },
      });
    } catch {
      return { kind: "transient" };
    }
    if (!response.ok) {
      return isInaccessibleStatus(response) ? { kind: "inaccessible" } : { kind: "transient" };
    }
    const found = itemsOf(await response.json().catch(() => null));
    if (!found) {
      return { kind: "transient" };
    }
    items.push(...found);
    if (found.length < 100) {
      break;
    }
  }
  return { kind: "ok", items };
}

async function pages<Item>(
  url: string,
  token: string,
  fetcher: Fetch,
  itemsOf: (body: unknown) => Item[] | null,
): Promise<Item[] | null> {
  const result = await fetchPages(url, token, fetcher, itemsOf);
  return result.kind === "ok" ? result.items : null;
}

/**
 * Reconciles org memberships returned by the user's own token (`GET /user/orgs`) against the App's installations
 * (`GET /orgs/{org}/installation`). Only orgs confirmed by the user's token are checked, so nothing private is leaked,
 * and orgs already present in `GET /user/installations` are skipped. Best-effort: returns `[]` on any error.
 */
async function reconcileUserOrgs(
  token: string,
  knownLogins: Set<string>,
  knownIds: Set<number>,
  fetcher: Fetch,
  mintAppJwt: AppJwtMint,
): Promise<ParsedInstallation[]> {
  const orgs = await pages("https://api.github.com/user/orgs", token, fetcher, (body) => {
    const parsed = OrgsPage.safeParse(body);
    return parsed.success ? parsed.data : null;
  });
  if (!orgs || orgs.length === 0) {
    return [];
  }
  const missing = [
    ...new Map(
      orgs
        .map((org) => org.login.trim())
        .filter((login) => login.length > 0 && !knownLogins.has(login.toLowerCase()))
        .map((login) => [login.toLowerCase(), login]),
    ).values(),
  ];
  if (missing.length === 0) {
    return [];
  }
  let jwt: string;
  try {
    jwt = await mintAppJwt();
  } catch {
    return [];
  }
  const found = await Promise.all(
    missing.map(async (org): Promise<ParsedInstallation | null> => {
      try {
        const response = await fetcher(
          `https://api.github.com/orgs/${encodeURIComponent(org)}/installation`,
          { headers: { ...HEADERS, Authorization: `Bearer ${jwt}` } },
        );
        if (!response.ok) {
          return null;
        }
        const parsed = InstallationItem.safeParse(await response.json().catch(() => null));
        return parsed.success && !knownIds.has(parsed.data.id) ? parsed.data : null;
      } catch {
        return null;
      }
    }),
  );
  return found.filter((item): item is ParsedInstallation => item !== null);
}

/**
 * Discovers installations of the App for the signed-in user: `GET /user/installations`, plus best-effort org
 * reconciliation (`GET /user/orgs` -> `GET /orgs/{org}/installation`) when `mintAppJwt` is available.
 */
async function discoverInstallations(
  token: string,
  fetcher: Fetch,
  mintAppJwt?: AppJwtMint,
): Promise<ParsedInstallation[] | null> {
  const installations = await pages(
    "https://api.github.com/user/installations",
    token,
    fetcher,
    (body) => {
      const parsed = InstallationsPage.safeParse(body);
      return parsed.success ? parsed.data.installations : null;
    },
  );
  if (!installations) {
    return null;
  }
  if (!mintAppJwt) {
    return installations;
  }
  const knownLogins = new Set(
    installations
      .map((item) => item.account?.login?.toLowerCase())
      .filter((login): login is string => Boolean(login)),
  );
  const knownIds = new Set(installations.map((item) => item.id));
  const reconciled = await reconcileUserOrgs(token, knownLogins, knownIds, fetcher, mintAppJwt);
  return reconciled.length > 0 ? [...installations, ...reconciled] : installations;
}

/** One installation the person's token reaches: its owner's login, the repos it sees there, and how the app shows it. */
export interface ListedInstallation {
  account: string | null;
  /** Null for a suspended or repo-inaccessible installation: its membership stays as it was. */
  repos: string[] | null;
  /** Null for an installation that is no account of the person's to show (an enterprise's). */
  summary: InstallationAccount | null;
}

async function resolveInstallationRepos(
  discovered: ParsedInstallation[],
  token: string,
  fetcher: Fetch,
): Promise<Map<string, ListedInstallation> | null> {
  const entries = await Promise.all(
    discovered.map(async (installation): Promise<[string, ListedInstallation] | null> => {
      if (installation.suspended_at) {
        return [
          String(installation.id),
          {
            account: installation.account?.login ?? null,
            repos: null,
            summary: accountOf(installation, null),
          },
        ];
      }
      const result = await fetchPages(
        `https://api.github.com/user/installations/${installation.id}/repositories`,
        token,
        fetcher,
        (body) => {
          const parsed = ReposPage.safeParse(body);
          return parsed.success
            ? parsed.data.repositories.flatMap(({ full_name: name }) =>
                parseRepoFullName(name) ? [name] : [],
              )
            : null;
        },
      );
      if (result.kind === "transient") {
        return null;
      }
      const repos = result.kind === "ok" ? result.items : null;
      return [
        String(installation.id),
        {
          account: installation.account?.login ?? null,
          repos,
          summary: accountOf(installation, repos),
        },
      ];
    }),
  );
  if (entries.some((entry) => entry === null)) {
    return null;
  }
  return new Map(entries.filter((entry): entry is [string, ListedInstallation] => entry !== null));
}

/**
 * The installations a person's token can reach and, in each, the repos it can see: `GET /user/installations` and
 * `GET /user/installations/{id}/repositories`. Null when GitHub could not answer all of it transiently, so nothing is
 * dropped on a partial outage.
 */
export async function listInstallations(
  token: string,
  fetcher: Fetch,
  mintAppJwt?: AppJwtMint,
): Promise<Map<string, ListedInstallation> | null> {
  const discovered = await discoverInstallations(token, fetcher, mintAppJwt);
  if (!discovered) {
    return null;
  }
  return resolveInstallationRepos(discovered, token, fetcher);
}

/** The parts of a person's account and of an installation that a sync needs. */
export interface SyncAccount {
  accessToken(): Promise<
    { kind: "ok"; token: string; login: string; userId: string } | { kind: string }
  >;
  claimInstallationSync(now: number, gapMs: number): Promise<boolean> | boolean;
  installationIds(): Promise<string[]> | string[];
  installationAccounts?(): Promise<InstallationAccount[] | null> | InstallationAccount[] | null;
  setInstallationAccounts?(accounts: InstallationAccount[]): Promise<void> | void;
  setInstallations(
    ids: string[],
    now: number,
    accounts: InstallationAccount[],
  ): Promise<void> | void;
}

export interface InstallationApi {
  join(
    member: Pick<Member, "user_id" | "login">,
    repos: string[],
    account: string | null,
    now: number,
  ): unknown;
  leave(userId: string): unknown;
  reposAdded(repos: string[], now: number): unknown;
  reposRemoved(repos: string[]): unknown;
  setSuspended(suspended: boolean): unknown;
  forget(): Promise<string[]>;
  route(target: DeliveryTarget, now: number): unknown;
}

/**
 * Reads the person's installations with their own token, joins each one with the repos they can see there, and leaves
 * the ones they no longer reach. A suspended one is kept as it was: it routes nothing until `unsuspend`. Discovered
 * accounts are saved as soon as `/user/installations` answers so a first sign-in or Settings check never stalls on
 * repository pagination. False when it did not complete: claimed too recently, signed out, or GitHub did not answer.
 */
export async function syncInstallations(
  account: SyncAccount,
  installation: (id: string) => InstallationApi,
  fetcher: Fetch,
  now: number,
  gapMs: number,
  mintAppJwt?: AppJwtMint,
): Promise<boolean> {
  if (!(await account.claimInstallationSync(now, gapMs))) {
    return false;
  }
  const answer = await account.accessToken();
  if (answer.kind !== "ok" || !("token" in answer)) {
    return false;
  }
  const discovered = await discoverInstallations(answer.token, fetcher, mintAppJwt);
  if (!discovered) {
    return false;
  }
  if (account.setInstallationAccounts) {
    const initialAccounts = sortedAccounts(
      discovered.flatMap((item) => {
        const summary = accountOf(item, null);
        return summary ? [summary] : [];
      }),
      answer.login,
    );
    const held = account.installationAccounts ? await account.installationAccounts() : null;
    if (held === null || (held.length === 0 && initialAccounts.length > 0)) {
      await account.setInstallationAccounts(initialAccounts);
    }
  }
  const listed = await resolveInstallationRepos(discovered, answer.token, fetcher);
  if (!listed) {
    return false;
  }
  const member = { user_id: answer.userId, login: answer.login };
  await Promise.all(
    [...listed].map(async ([id, { account: owner, repos }]) => {
      if (repos) {
        await installation(id).join(member, repos, owner, now);
      }
    }),
  );
  const previousIds = await account.installationIds();
  await Promise.all(
    previousIds.filter((id) => !listed.has(id)).map((id) => installation(id).leave(answer.userId)),
  );
  const accounts = [...listed.values()].flatMap(({ summary }) => (summary ? [summary] : []));
  await account.setInstallations([...listed.keys()], now, sortedAccounts(accounts, answer.login));
  return true;
}

/** The person's own account first, then the rest by name. */
function sortedAccounts(accounts: InstallationAccount[], login: string): InstallationAccount[] {
  const own = (entry: InstallationAccount) =>
    entry.account.toLowerCase() === login.toLowerCase() ? 0 : 1;
  return accounts.toSorted(
    (left, right) =>
      own(left) - own(right) ||
      left.account.localeCompare(right.account, "en", { sensitivity: "base" }),
  );
}
