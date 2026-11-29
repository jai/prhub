import { env, SELF } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import type { AboutStatus } from "../../../src/about.ts";
import { parseRepoFullName } from "../../../src/ids.ts";
import {
  backfillSearchIndex,
  deleteSearchRepos,
  deleteSearchUser,
  querySearchIndex,
  type SearchResponseBody,
  upsertSearchItems,
} from "../../../src/search-index.ts";

const AUTH = { Authorization: "Bearer runtime-app-token" };

function repo(name: string) {
  const parsed = parseRepoFullName(name);
  if (!parsed) {
    throw new Error(`invalid repo ${name}`);
  }
  return parsed;
}

describe("D1 FTS5 PR search index (runtime)", () => {
  it("upserts, searches with FTS5 prefix + #number + state/repo filters, and enforces user isolation", async () => {
    const db = env.SEARCH_DB;
    if (!db) {
      throw new Error("SEARCH_DB binding missing in runtime test");
    }

    await upsertSearchItems(db, "runtime-test", [
      {
        repo: repo("acme/web"),
        number: 412,
        title: "Add payment retry logic for checkout",
        state: "open",
        author: "octocat",
        updated_at: "2026-11-29T05:00:00Z",
      },
      {
        repo: repo("acme/api"),
        number: 88,
        title: "Fix webhook signature timing check",
        state: "merged",
        author: "mona",
        updated_at: "2026-11-28T10:00:00Z",
      },
      {
        repo: repo("acme/web"),
        number: 99,
        title: "Revert broken retry backoff",
        state: "closed",
        author: "hubot",
        updated_at: "2026-11-27T08:00:00Z",
      },
    ]);

    // Another user's row must never appear in runtime-test queries.
    await upsertSearchItems(db, "user:other", [
      {
        repo: repo("other/secret"),
        number: 1,
        title: "Add payment retry logic for checkout",
        state: "open",
        author: "other",
        updated_at: "2026-11-29T06:00:00Z",
      },
    ]);

    // Full-text prefix query via HTTP route (`sync=0` skips outbound backfill in test)
    const response = await SELF.fetch("https://example.test/prs/search?q=ret&sync=0", {
      headers: AUTH,
    });
    expect(response.status).toBe(200);
    const body = await response.json<SearchResponseBody>();
    expect(body.indexed_count).toBe(3);
    expect(body.items.map((i) => `${i.repo}#${i.number}`)).toEqual(["acme/web#412", "acme/web#99"]);

    // State filter
    const mergedOnly = await SELF.fetch("https://example.test/prs/search?state=merged&sync=0", {
      headers: AUTH,
    });
    expect((await mergedOnly.json<SearchResponseBody>()).items.map((i) => i.number)).toEqual([88]);

    // Exact #number lookup
    const byNumber = await SELF.fetch("https://example.test/prs/search?q=%23412&sync=0", {
      headers: AUTH,
    });
    expect((await byNumber.json<SearchResponseBody>()).items.map((i) => i.number)).toEqual([412]);

    // Updating an existing PR updates FTS5 content cleanly
    await upsertSearchItems(db, "runtime-test", [
      {
        repo: repo("acme/web"),
        number: 412,
        title: "Ship idempotent checkout worker",
        state: "merged",
        author: "octocat",
        updated_at: "2026-11-29T05:30:00Z",
      },
    ]);
    const updated = await querySearchIndex(db, "runtime-test", {
      query: "idempotent",
      state: "merged",
      repo: null,
      limit: 10,
    });
    expect(updated.items.map((i) => i.number)).toEqual([412]);

    // Removing a repo drops its rows immediately
    await deleteSearchRepos(db, "runtime-test", ["acme/api"]);
    const afterRepoDrop = await querySearchIndex(db, "runtime-test", {
      query: "",
      state: "all",
      repo: null,
      limit: 10,
    });
    expect(afterRepoDrop.items.map((i) => i.repo)).toEqual(["acme/web", "acme/web"]);

    // `/about/status.json` reflects live D1 aggregate counts
    const aboutStatus = await (
      await SELF.fetch("https://example.test/about/status.json")
    ).json<AboutStatus>();
    expect(aboutStatus.search.enabled).toBe(true);
    expect(aboutStatus.search.indexed_prs).toBe(3); // 2 for runtime-test + 1 for user:other
    expect(aboutStatus.components.search_d1).toBe("live");

    // Delete Account cleans up all rows for that user only
    await deleteSearchUser(db, "runtime-test");
    const afterDelete = await querySearchIndex(db, "runtime-test", {
      query: "",
      state: "all",
      repo: null,
      limit: 10,
    });
    expect(afterDelete.items).toEqual([]);
  });

  it("backfills from GitHub GraphQL and pauses cleanly when rate limit reserve is reached", async () => {
    let calls = 0;
    const fakeFetch: typeof fetch = async () => {
      calls += 1;
      return new Response(
        JSON.stringify({
          data: {
            search: {
              pageInfo: { hasNextPage: true, endCursor: "cursor-2" },
              nodes: [
                {
                  __typename: "PullRequest",
                  number: 501,
                  title: "Backfilled pull request",
                  state: "MERGED",
                  updatedAt: "2026-11-29T04:00:00Z",
                  author: { login: "octocat" },
                  repository: { nameWithOwner: "acme/core" },
                },
              ],
            },
          },
        }),
        {
          status: 200,
          headers: {
            "content-type": "application/json",
            "x-ratelimit-limit": "5000",
            "x-ratelimit-remaining": "50", // Below reserve -> stops after page 1
            "x-ratelimit-reset": String(Math.floor((Date.now() + 1_200_000) / 1000)),
          },
        },
      );
    };

    const result = await backfillSearchIndex(env, {
      force: true,
      fetcher: fakeFetch,
      now: Date.now(),
    });
    expect(calls).toBe(1);
    expect(result.synced).toBe(1);
    expect(result.indexed_count).toBe(1);
    expect(result.rate_limited_until).not.toBeNull();

    const queried = await querySearchIndex(env.SEARCH_DB!, "runtime-test", {
      query: "Backfilled",
      state: "merged",
      repo: null,
      limit: 10,
    });
    expect(queried.items.map((i) => i.number)).toEqual([501]);
  });
});
