import { describe, expect, it } from "vitest";
import {
  normalizeSearchState,
  parseSearchInput,
  parseSearchQueryParams,
  parseWebhookSearchItem,
  searchUserKey,
} from "../../src/search-index.ts";

describe("search-index pure helpers", () => {
  it("normalizes open, merged, and closed PR states", () => {
    expect(normalizeSearchState("OPEN")).toBe("open");
    expect(normalizeSearchState("MERGED")).toBe("merged");
    expect(normalizeSearchState("closed", true)).toBe("merged");
    expect(normalizeSearchState("closed", "2026-11-29T05:00:00Z")).toBe("merged");
    expect(normalizeSearchState("closed", false)).toBe("closed");
    expect(normalizeSearchState(null)).toBe("open");
  });

  it("parses exact PR numbers and safe FTS5 prefix queries", () => {
    expect(parseSearchInput("")).toEqual({ ftsQuery: null, prNumber: null });
    expect(parseSearchInput("   ")).toEqual({ ftsQuery: null, prNumber: null });
    expect(parseSearchInput("#412")).toEqual({ ftsQuery: null, prNumber: 412 });
    expect(parseSearchInput("412")).toEqual({ ftsQuery: null, prNumber: 412 });
    expect(parseSearchInput("retry checkout")).toEqual({
      ftsQuery: '"retry"* "checkout"*',
      prNumber: null,
    });
    expect(parseSearchInput('acme/web: "drop"; OR (test)')).toEqual({
      ftsQuery: '"acme/web"* "drop"* "OR"* "test"*',
      prNumber: null,
    });
  });

  it("parses and clamps query parameters", () => {
    const parsed = parseSearchQueryParams(
      new URLSearchParams("q=checkout&state=merged&repo=acme/web&limit=200"),
    );
    expect(parsed).toEqual({
      query: "checkout",
      state: "merged",
      repo: "acme/web",
      limit: 50,
    });

    const defaults = parseSearchQueryParams(new URLSearchParams("state=invalid&repo=not-a-repo"));
    expect(defaults).toEqual({
      query: "",
      state: "all",
      repo: null,
      limit: 30,
    });
  });

  it("extracts searchable metadata directly from webhook payloads", () => {
    const prItem = parseWebhookSearchItem("pull_request", {
      repository: { full_name: "acme/web" },
      pull_request: {
        number: 77,
        title: "Add offline search tab",
        state: "closed",
        merged: true,
        updated_at: "2026-11-29T05:10:00Z",
        user: { login: "octocat" },
      },
    });
    expect(prItem).toEqual({
      repo: "acme/web",
      number: 77,
      title: "Add offline search tab",
      state: "merged",
      author: "octocat",
      updated_at: "2026-11-29T05:10:00Z",
    });

    const commentItem = parseWebhookSearchItem("issue_comment", {
      repository: { full_name: "acme/api" },
      issue: {
        number: 19,
        title: "Rate limit guard",
        state: "open",
        updated_at: "2026-11-29T05:11:00Z",
        pull_request: { merged_at: null },
        user: { login: "mona" },
      },
    });
    expect(commentItem).toEqual({
      repo: "acme/api",
      number: 19,
      title: "Rate limit guard",
      state: "open",
      author: "mona",
      updated_at: "2026-11-29T05:11:00Z",
    });
  });

  it("scopes hosted and self-hosted user keys cleanly", () => {
    expect(searchUserKey({ SIGNED_IN_USER_ID: "4242", GITHUB_LOGIN: "octocat" })).toBe("user:4242");
    expect(searchUserKey({ GITHUB_LOGIN: "octocat" })).toBe("octocat");
    expect(searchUserKey({})).toBe("self");
  });
});
