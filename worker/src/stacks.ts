import type { RepoFullName } from "./ids.ts";

/** Minimal open PR branch info from a repository's full open-PR graph. */
export interface OpenPullRequestBranch {
  number: number;
  headRefName: string;
  baseRefName: string;
  /** Fork PRs cannot serve as the base branch of an in-repo stacked PR. */
  isCrossRepository?: boolean;
}

/**
 * Compact stack metadata attached to open PRs that belong to a stack of size >= 2.
 *
 * `id` is deterministic from the repo and the stack's root (bottom) PR so disjoint visible members
 * (e.g. #2 and #4 of a 4-PR stack) share the exact same `stack.id`.
 */
export interface PullRequestStack {
  id: string;
  /** 1-based base-first order in the full open-PR stack (1 = bottom PR). */
  position: number;
  /** Full open-PR stack size in that repository. */
  total: number;
}

/**
 * Resolves `baseRefName -> headRefName` chains across ALL open PRs of one repository.
 *
 * - Ignores cycles (and any branches feeding into a cycle).
 * - Ignores cross-repo (fork) PRs and PRs whose head is the default branch as stack parents.
 * - Ignores single PRs (stack size < 2), including PRs targeting the default branch with no children.
 * - Orders branching/forked stacks deterministically in base-first DFS pre-order (children by PR number asc).
 */
export function resolveRepoStacks(
  repo: RepoFullName,
  pullRequests: readonly OpenPullRequestBranch[],
  defaultBranch: string | null = null,
): Map<number, PullRequestStack> {
  const byNumber = new Map<number, OpenPullRequestBranch>();
  for (const pr of pullRequests) {
    if (Number.isInteger(pr.number) && pr.number > 0 && !byNumber.has(pr.number)) {
      byNumber.set(pr.number, pr);
    }
  }
  const sorted = [...byNumber.values()].sort((a, b) => a.number - b.number);

  // Map each eligible in-repo head branch to its owning PR (earliest PR number wins if ambiguous).
  const byHead = new Map<string, OpenPullRequestBranch>();
  for (const pr of sorted) {
    if (
      !pr.headRefName ||
      pr.isCrossRepository === true ||
      pr.headRefName === pr.baseRefName ||
      (defaultBranch !== null && pr.headRefName === defaultBranch)
    ) {
      continue;
    }
    if (!byHead.has(pr.headRefName)) {
      byHead.set(pr.headRefName, pr);
    }
  }

  const parentOf = (pr: OpenPullRequestBranch): OpenPullRequestBranch | null => {
    if (
      !pr.baseRefName ||
      pr.baseRefName === pr.headRefName ||
      (defaultBranch !== null && pr.baseRefName === defaultBranch)
    ) {
      return null;
    }
    const candidate = byHead.get(pr.baseRefName);
    if (!candidate || candidate.number === pr.number) {
      return null;
    }
    return candidate;
  };

  // Walk parent pointers to find each PR's acyclic root (or null if it participates in / feeds into a cycle).
  const rootByNumber = new Map<number, number | null>();
  for (const pr of sorted) {
    if (rootByNumber.has(pr.number)) {
      continue;
    }
    const visiting = new Set<number>();
    let current: OpenPullRequestBranch | null = pr;
    let resolvedRoot: number | null = null;
    while (current !== null) {
      if (rootByNumber.has(current.number)) {
        resolvedRoot = rootByNumber.get(current.number) ?? null;
        break;
      }
      if (visiting.has(current.number)) {
        resolvedRoot = null;
        break;
      }
      visiting.add(current.number);
      const parent = parentOf(current);
      if (parent === null) {
        resolvedRoot = current.number;
        break;
      }
      current = parent;
    }
    for (const number of visiting) {
      rootByNumber.set(number, resolvedRoot);
    }
  }

  // Build parent -> children adjacency list (already sorted by PR number asc) for acyclic PRs.
  const childrenByNumber = new Map<number, number[]>();
  const roots = new Set<number>();
  for (const pr of sorted) {
    const root = rootByNumber.get(pr.number) ?? null;
    if (root === null) {
      continue;
    }
    roots.add(root);
    const parent = parentOf(pr);
    if (parent !== null && (rootByNumber.get(parent.number) ?? null) !== null) {
      const list = childrenByNumber.get(parent.number) ?? [];
      list.push(pr.number);
      childrenByNumber.set(parent.number, list);
    }
  }

  const result = new Map<number, PullRequestStack>();
  const repoKey = repo.toLowerCase();
  for (const root of [...roots].sort((a, b) => a - b)) {
    const ordered: number[] = [];
    const stack: number[] = [root];
    while (stack.length > 0) {
      const current = stack.pop();
      if (current === undefined) {
        continue;
      }
      ordered.push(current);
      const children = childrenByNumber.get(current);
      if (children) {
        for (let index = children.length - 1; index >= 0; index -= 1) {
          stack.push(children[index]!);
        }
      }
    }
    if (ordered.length < 2) {
      continue;
    }
    const id = `${repoKey}#${root}`;
    const total = ordered.length;
    ordered.forEach((number, index) => {
      result.set(number, { id, position: index + 1, total });
    });
  }
  return result;
}
