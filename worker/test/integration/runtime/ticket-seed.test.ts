import { env } from "cloudflare:workers";
import { runInDurableObject } from "cloudflare:test";
import { expect, test, vi } from "vitest";
import type { Env } from "../../../src/env.ts";
import { PrIndex } from "../../../src/pr-index.ts";
import { prNode } from "../../support/pr-node.ts";

test("PrIndex tick seeds bot-authored draft and ready PRs from assigned Linear tickets, deduplicates search hits, skips closed PRs, and caches Linear", async () => {
  let linearSeedCalls = 0;
  let probeCalls = 0;
  let draft20 = true;
  let updated20 = "2026-06-02T10:00:00Z";

  const nodesByNumber: Record<number, () => ReturnType<typeof prNode>> = {
    99: () =>
      prNode({
        number: 99,
        title: "fix: Owner PR qualifying twice [OPS-100]",
        headRefName: "alex/ops-100",
        repository: { nameWithOwner: "acme/infra", viewerDefaultMergeMethod: "SQUASH" },
        state: "OPEN",
        isDraft: false,
        updatedAt: "2026-06-02T09:00:00Z",
        author: {
          __typename: "User",
          login: "runtime-test",
          avatarUrl: "https://avatars.example/alex",
        },
        viewerDidAuthor: true,
        reviewRequests: { nodes: [] },
      }),
    20: () =>
      prNode({
        number: 20,
        title: "feat: Sync deployment settings [OPS-101]",
        body: "Template example: PLACEHOLDER-999",
        headRefOid: "0".repeat(40),
        headRefName: "agent/ops-101-single",
        repository: { nameWithOwner: "acme/infra", viewerDefaultMergeMethod: "SQUASH" },
        state: "OPEN",
        isDraft: draft20,
        updatedAt: updated20,
        author: {
          __typename: "User",
          login: "build-bot",
          avatarUrl: "https://avatars.example/bot",
        },
        viewerDidAuthor: false,
        reviewRequests: { nodes: [] },
        reviews: { nodes: [] },
        latestReviews: {
          nodes: [
            {
              author: { login: "reviewer" },
              state: "APPROVED",
              submittedAt: "2026-06-02T10:01:00Z",
              commit: { oid: "0".repeat(40) },
            },
          ],
        },
      }),
    30: () =>
      prNode({
        number: 30,
        title: "feat: Update service routing entries [OPS-102]",
        headRefName: "agent/ops-102-routing",
        repository: { nameWithOwner: "acme/infra", viewerDefaultMergeMethod: "SQUASH" },
        state: "OPEN",
        isDraft: false,
        updatedAt: "2026-06-02T10:05:00Z",
        author: {
          __typename: "User",
          login: "build-bot",
          avatarUrl: "https://avatars.example/bot",
        },
        viewerDidAuthor: false,
        reviewRequests: { nodes: [] },
      }),
  };

  vi.stubGlobal("fetch", async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input instanceof Request ? input.url : input);
    const bodyText = typeof init?.body === "string" ? init.body : "";
    if (url === "https://api.linear.app/graphql") {
      const parsed = JSON.parse(bodyText) as { query?: string };
      const query = parsed.query ?? "";
      if (query.includes("PRHubAssignedTicketPulls")) {
        linearSeedCalls += 1;
        return Response.json({
          data: {
            viewer: {
              name: "Alex Doe",
              assignedIssues: {
                nodes: [
                  {
                    identifier: "OPS-100",
                    attachments: {
                      nodes: [
                        {
                          url: "https://github.com/acme/infra/pull/99",
                          metadata: { status: "open", closedAt: null, mergedAt: null },
                        },
                      ],
                    },
                  },
                  {
                    identifier: "OPS-101",
                    attachments: {
                      nodes: [
                        ...[11, 12, 13, 14, 15, 16].map((n) => ({
                          url: `https://github.com/acme/infra/pull/${n}`,
                          metadata: { status: "closed", closedAt: "2026-06-01T08:00:00Z" },
                        })),
                        {
                          url: "https://github.com/acme/infra/pull/17",
                          metadata: { status: "open", closedAt: null, mergedAt: null },
                        },
                        {
                          url: "https://github.com/acme/infra/pull/20",
                          metadata: {
                            status: "draft",
                            draft: true,
                            closedAt: null,
                            mergedAt: null,
                          },
                        },
                      ],
                    },
                  },
                  {
                    identifier: "OPS-102",
                    attachments: {
                      nodes: [
                        {
                          url: "https://github.com/acme/infra/pull/30",
                          metadata: { status: "inReview", closedAt: null, mergedAt: null },
                        },
                      ],
                    },
                  },
                ],
              },
            },
          },
        });
      }
      const pairs = [...query.matchAll(/(t\d+):\s*issue\(id:\s*"([^"]+)"\)/g)];
      const missing = pairs.filter(([, , key]) => key === "PLACEHOLDER-999");
      if (missing.length > 0) {
        return Response.json({
          data: null,
          errors: missing.map(([, alias]) => ({
            message: "Entity not found: Issue",
            path: [alias],
          })),
        });
      }
      const data: Record<string, unknown> = {};
      for (const match of pairs) {
        const alias = match[1]!;
        const key = match[2]!;
        data[alias] = {
          identifier: key,
          title: `Ticket ${key}`,
          url: `https://linear.app/acme/issue/${key}`,
          state: { name: "In Progress", type: "started", color: "#f2c94c" },
          assignee: { name: "Alex Doe", avatarUrl: "https://avatars.example/alex" },
          delegate: { name: "AutoBot", avatarUrl: "https://avatars.example/bot" },
          labels: { nodes: [] },
        };
      }
      return Response.json({ data });
    }
    if (url === "https://api.github.com/graphql") {
      const parsed = JSON.parse(bodyText) as { query?: string; variables?: { q?: string } };
      const query = parsed.query ?? "";
      if (query.includes("search(query:")) {
        const q = parsed.variables?.q ?? "";
        const nodes = q.includes("author:runtime-test")
          ? [
              {
                number: 99,
                updatedAt: "2026-06-02T09:00:00Z",
                author: { __typename: "User" },
                repository: { nameWithOwner: "acme/infra" },
                commits: { nodes: [{ commit: { statusCheckRollup: { state: "SUCCESS" } } }] },
              },
            ]
          : [];
        return Response.json({
          data: { search: { pageInfo: { hasNextPage: false, endCursor: null }, nodes } },
        });
      }
      if (query.includes("defaultBranchRef")) {
        return Response.json({
          data: {
            r0: {
              defaultBranchRef: { name: "main" },
              pullRequests: { pageInfo: { hasNextPage: false, endCursor: null }, nodes: [] },
            },
          },
        });
      }
      if (query.includes("isDraft updatedAt repository")) {
        probeCalls += 1;
        const data: Record<string, unknown> = {};
        for (const match of query.matchAll(/(p\d+):[\s\S]*?pullRequest\(number:\s*(\d+)\)/g)) {
          const alias = match[1]!;
          const num = Number(match[2]);
          expect(num).not.toBe(99);
          if (num === 17) {
            data[alias] = {
              pullRequest: {
                number: 17,
                state: "CLOSED",
                isDraft: true,
                updatedAt: "2026-06-01T08:05:00Z",
                repository: { nameWithOwner: "acme/infra" },
                commits: { nodes: [] },
              },
            };
          } else if (num === 20) {
            data[alias] = {
              pullRequest: {
                number: 20,
                state: "OPEN",
                isDraft: draft20,
                updatedAt: updated20,
                repository: { nameWithOwner: "acme/infra" },
                commits: { nodes: [{ commit: { statusCheckRollup: { state: "PENDING" } } }] },
              },
            };
          } else if (num === 30) {
            data[alias] = {
              pullRequest: {
                number: 30,
                state: "OPEN",
                isDraft: false,
                updatedAt: "2026-06-02T10:05:00Z",
                repository: { nameWithOwner: "acme/infra" },
                commits: { nodes: [{ commit: { statusCheckRollup: { state: "SUCCESS" } } }] },
              },
            };
          }
        }
        return Response.json({ data });
      }
      const data: Record<string, unknown> = {};
      for (const match of query.matchAll(/(p\d+):[\s\S]*?pullRequest\(number:\s*(\d+)\)/g)) {
        const alias = match[1]!;
        const num = Number(match[2]);
        const builder = nodesByNumber[num];
        data[alias] = { pullRequest: builder ? builder() : null };
      }
      return Response.json({ data });
    }
    if (url.startsWith("https://api.github.com/repos/") && url.includes("/pulls/")) {
      const headers = new Headers(
        init?.headers ?? (input instanceof Request ? input.headers : undefined),
      );
      if (headers.get("accept") === "application/vnd.github.v3.diff") {
        return new Response("diff --git a/a b/a\n", { status: 200 });
      }
      const numMatch = url.match(/\/pulls\/(\d+)$/);
      const num = numMatch ? Number(numMatch[1]) : 0;
      const node = nodesByNumber[num]?.();
      return Response.json({
        head: { sha: node?.headRefOid ?? "0".repeat(40) },
        base: { ref: node?.baseRefName ?? "main" },
      });
    }
    if (url.startsWith("https://api.github.com/repos/")) {
      return new Response("Not Found", { status: 404 });
    }
    throw new Error(`Unexpected URL in test: ${url}`);
  });

  const stub = env.PR_INDEX.getByName("ticket-seed-runtime");
  await runInDurableObject(stub, async (_instance, state) => {
    const queuedJobs: { kind: string; number: number }[] = [];
    const fakeAiJobs = {
      idFromName: () => "ai-jobs-id",
      get: () => ({
        enqueue: async (job: { kind: string; number: number }) => {
          queuedJobs.push({ kind: job.kind, number: job.number });
        },
      }),
    };
    const testEnv: Env = {
      ...(env as unknown as Env),
      LINEAR_API_KEY: "lin_runtime_test",
      BOT_AUTHORS: "build-bot",
      CLAUDE_CODE_OAUTH_TOKEN: "oauth_test",
      AGENT: {} as Env["AGENT"],
      AI_JOBS: fakeAiJobs as unknown as Env["AI_JOBS"],
    };
    const index = new PrIndex(state, testEnv);
    const t0 = Date.now();
    await index.tick(t0);
    await index.alarm();
    await index.alarm();
    await index.alarm();

    const listed = await index.rows();
    const byNumber = new Map(listed.prs.map((row) => [row.number, row]));
    expect([...byNumber.keys()].toSorted((a, b) => a - b)).toEqual([20, 30, 99]);
    expect(listed.prs.length).toBe(3);
    expect(byNumber.get(20)?.status?.list).toBe("mine");
    expect(byNumber.get(20)?.status?.draft).toBe(true);
    expect(byNumber.get(20)?.status?.latestReviewAt).toBe("2026-06-02T10:01:00Z");
    expect(byNumber.get(20)?.status?.approvalsOnHead).toBe(1);
    expect(byNumber.get(20)?.status?.requestedBy?.name).toBe("Alex Doe");
    expect(byNumber.get(20)?.status?.agent?.name).toBe("AutoBot");
    expect(byNumber.get(20)?.tickets.map((t) => t.key)).toEqual(["OPS-101"]);
    expect(byNumber.get(30)?.status?.list).toBe("mine");
    expect(byNumber.get(30)?.status?.draft).toBe(false);
    expect(byNumber.get(99)?.status?.list).toBe("mine");
    const queuedKeyLineNumbers = () =>
      queuedJobs
        .filter((job) => job.kind === "key_lines")
        .map((job) => job.number)
        .toSorted((a, b) => a - b);
    expect(queuedKeyLineNumbers()).toEqual([30, 99]);
    expect(linearSeedCalls).toBe(1);
    expect(probeCalls).toBe(1);

    draft20 = false;
    updated20 = "2026-06-02T10:15:00Z";
    await index.tick(t0 + 60_000);
    await index.alarm();
    expect(linearSeedCalls).toBe(1);
    const afterReady = new Map((await index.rows()).prs.map((row) => [row.number, row]));
    expect(afterReady.get(20)?.status?.draft).toBe(false);
    expect(queuedKeyLineNumbers()).toEqual([20, 30, 99]);

    await state.storage.deleteAlarm();
  });
});
