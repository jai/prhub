import { describe, expect, it } from "vitest";
import { aboutResponse, buildAboutStatus } from "../../src/about.ts";
import type { Env } from "../../src/env.ts";
import { worldviewResponse } from "../../src/worldview.ts";

function minimalEnv(overrides: Partial<Env> = {}): Env {
  return {
    GITHUB_TOKEN: "",
    DIFFS: {} as R2Bucket,
    PR_INDEX: {} as DurableObjectNamespace<never>,
    AI_JOBS: {} as DurableObjectNamespace<never>,
    ...overrides,
  } as Env;
}

describe("about architecture map", () => {
  it("reports planned search components when SEARCH_DB is unset", async () => {
    const status = await buildAboutStatus(
      minimalEnv({
        HOSTED: "on",
        WEBHOOK_SECRET: "secret",
        FEEDBACKKIT_URL: "https://example.invalid",
        FEEDBACKKIT_TOKEN: "tok",
        FEEDBACKKIT_APP: "prhub",
      }),
      1_700_000_000_000,
    );

    expect(status.mode).toBe("hosted");
    expect(status.features.webhooks).toBe(true);
    expect(status.features.feedbackkit).toBe(true);
    expect(status.features.search_index).toBe(false);
    expect(status.search).toEqual({
      enabled: false,
      indexed_prs: 0,
      indexed_repos: 0,
      storage: "planned",
    });
    expect(status.components.apps).toBe("live");
    expect(status.components.worker).toBe("live");
    expect(status.components.webhooks).toBe("live");
    expect(status.components.do_storage).toBe("live");
    expect(status.components.search_d1).toBe("unbuilt");
    expect(status.components.search_sync).toBe("unbuilt");
    expect(status.components.search_tab).toBe("unbuilt");
    expect(status.summary.planned).toBe(3);
  });

  it("reports live search components and aggregate counts when SEARCH_DB is bound", async () => {
    const fakeDb = {
      prepare: () => ({
        first: async () => ({ pr_count: 42, repo_count: 5 }),
      }),
    } as unknown as D1Database;

    const status = await buildAboutStatus(minimalEnv({ SEARCH_DB: fakeDb }), 1_700_000_000_000);

    expect(status.features.search_index).toBe(true);
    expect(status.search).toEqual({
      enabled: true,
      indexed_prs: 42,
      indexed_repos: 5,
      storage: "d1-fts5",
    });
    expect(status.components.search_d1).toBe("live");
    expect(status.components.search_sync).toBe("live");
    expect(status.components.search_tab).toBe("live");
    expect(status.summary.planned).toBe(0);
  });

  it("renders public-safe HTML for /about and /about/worldview", async () => {
    const about = aboutResponse();
    expect(about.status).toBe(200);
    expect(about.headers.get("Content-Type")).toContain("text/html");
    const aboutHtml = await about.text();
    expect(aboutHtml).toContain("PRHub — Live Architecture Map");
    expect(aboutHtml).toContain("D1 PR Search (FTS5)");
    expect(aboutHtml).toContain("Planned (gray");
    expect(aboutHtml).toContain("/about/status.json");

    const worldview = worldviewResponse();
    expect(worldview.status).toBe(200);
    const worldviewHtml = await worldview.text();
    expect(worldviewHtml).toContain("PRHub — 30-Second Mental Model");
    expect(worldviewHtml).toContain("/about/status.json");
  });
});
