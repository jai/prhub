import { SELF } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import type { AboutStatus } from "../../../src/about.ts";

describe("GET /about routes", () => {
  it("serves the architecture map, worldview, and status.json without auth", async () => {
    const page = await SELF.fetch("https://example.test/about");
    expect(page.status).toBe(200);
    expect(page.headers.get("content-type")).toContain("text/html");
    expect(await page.text()).toContain("PRHub — Live Architecture Map");

    const worldview = await SELF.fetch("https://example.test/about/worldview");
    expect(worldview.status).toBe(200);
    expect(await worldview.text()).toContain("PRHub — 30-Second Mental Model");

    const statusResponse = await SELF.fetch("https://example.test/about/status.json");
    expect(statusResponse.status).toBe(200);
    expect(statusResponse.headers.get("cache-control")).toBe("no-store");
    const status = await statusResponse.json<AboutStatus>();
    expect(status.components.worker).toBe("live");
    expect(status.components.search_d1).toBe("unbuilt");
    expect(status.summary.planned).toBe(3);
  });
});
