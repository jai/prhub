import { env } from "cloudflare:workers";
import { createExecutionContext } from "cloudflare:test";
import { expect, test, vi } from "vitest";
import type { Env } from "../../../src/env.ts";
import type { ReviewWeek } from "../../../src/github.ts";
import { actingEnvFor } from "../../../src/hosted.ts";
import type { PrId } from "../../../src/ids.ts";
import worker from "../../../src/index.ts";
import { readStates } from "../../../src/pr-states.ts";
import { prNode } from "../../support/pr-node.ts";

function assignees(logins: string[], totalCount = logins.length, hasNextPage = false) {
  return { totalCount, nodes: logins.map((login) => ({ login })), pageInfo: { hasNextPage } };
}

const fullPage = Array.from({ length: 20 }, (_, index) => `Developer${index + 1}`);
const fixtures = [
  {
    fields: {
      author: { login: "BuildAgent", __typename: "Bot" },
      assignees: assignees(["DevOne", "dev-two"]),
    },
    wire: { author: "BuildAgent", author_type: "Bot", assignees: ["DevOne", "dev-two"] },
  },
  {
    fields: { author: { login: "KnownUser", __typename: "User" }, assignees: assignees([]) },
    wire: { author: "KnownUser", author_type: "User", assignees: [] },
  },
  { fields: { author: { login: "legacy-bot" } }, wire: { author: "legacy-bot" } },
  { fields: { author: null, assignees: null }, wire: { author: null } },
  {
    fields: { author: null, assignees: assignees(["DevOne"], 1, true) },
    wire: { author: null },
  },
  { fields: { author: null, assignees: assignees([], 1) }, wire: { author: null } },
  {
    fields: { author: null, assignees: { ...assignees(["DevOne"]), nodes: [null] } },
    wire: { author: null },
  },
  {
    fields: {
      author: { login: "KnownUser", __typename: "User" },
      assignees: assignees(["DevOne"]),
    },
    wire: { author: "KnownUser", author_type: "User" },
  },
  {
    fields: { author: { login: "BuildAgent", __typename: "Bot" }, assignees: assignees([]) },
    wire: { author: "BuildAgent", assignees: [] },
  },
  {
    fields: { author: null, assignees: { totalCount: 0, nodes: [] } },
    wire: { author: null },
  },
  { fields: { author: { login: "LegacyUser" } }, wire: { author: "LegacyUser" } },
  {
    fields: { author: null, assignees: assignees(fullPage) },
    wire: { author: null, assignees: fullPage },
  },
  {
    fields: { author: null, assignees: assignees([...fullPage, "ExtraDeveloper"]) },
    wire: { author: null },
  },
  { fields: { author: null, assignees: assignees(["DevOne", "devone"]) }, wire: { author: null } },
];

test.each(["self-hosted", "hosted delegated"])(
  "%s /prs/states returns only verified GitHub metadata",
  async (mode) => {
    const hosted = mode === "hosted delegated";
    const login = "example-owner";
    const account = { kind: "ok", userId: "4242", login, token: "example-viewer-grant" } as const;
    const caller: Record<string, string> = hosted
      ? { "X-PRHub-Service-Token": "example-service-token", "X-PRHub-User-Id": account.userId }
      : { Authorization: "Bearer example-hub-token" };
    const base = env as unknown as Env;
    const owner = {
      ...base,
      GITHUB_LOGIN: login,
    };
    const indexNames: string[] = [];
    const workerEnv: Env = {
      ...owner,
      HUB_TOKEN: "example-hub-token",
      ...(hosted && {
        HOSTED: "on",
        GITHUB_APP_CLIENT_ID: "example-client",
        GITHUB_APP_CLIENT_SECRET: "example-secret",
        TOKEN_ENCRYPTION_KEY: "example-key",
        SERVICE_TOKEN: "example-service-token",
        SERVICE_USER_ID: account.userId,
        USER_ACCOUNTS: {
          idFromName: (name: string) => name,
          get: (name: string) => {
            expect(name).toBe(`user:${account.userId}`);
            return { accessToken: async () => account };
          },
        } as unknown as Env["USER_ACCOUNTS"],
        INSTALLATIONS: {} as Env["INSTALLATIONS"],
      }),
      PR_INDEX: {
        idFromName: (name: string) => name,
        get: (name: string) => {
          indexNames.push(name);
          return {
            states: async (refs: PrId[], week: ReviewWeek | null) => {
              const acting = name.startsWith("user:")
                ? await actingEnvFor(workerEnv, name.slice("user:".length))
                : owner;
              if (!acting) throw new Error("test index could not resolve its GitHub grant");
              return { answer: await readStates(refs, week, acting), githubCalls: 1 };
            },
          };
        },
      } as unknown as Env["PR_INDEX"],
    };
    const graphqlQueries: string[] = [];
    vi.stubGlobal("fetch", async (input: string, init: RequestInit) => {
      const headers = new Headers(init.headers);
      expect(headers.get("Authorization")).toBe(
        `Bearer ${hosted ? account.token : owner.GITHUB_TOKEN}`,
      );
      if (input === "https://api.github.com/repos/acme/app/contents/.policy.yml?ref=main") {
        return new Response(null, { status: 404 });
      }
      expect(input).toBe("https://api.github.com/graphql");
      graphqlQueries.push(JSON.parse(String(init.body)).query);
      return Response.json({
        data: {
          r0: Object.fromEntries(
            fixtures.flatMap(({ fields }, index) => [
              [`p${index}`, prNode({ author: fields.author && { login: fields.author.login } })],
              [`m${index}`, index === 10 ? null : fields],
            ]),
          ),
        },
        errors:
          graphqlQueries.length === 1
            ? [
                { path: ["r0", "m7", "assignees", "nodes", 0, "login"] },
                { path: ["r0", "m8", "author", "__typename"] },
                { path: ["r0", "p1", "author", "name"] },
                { type: "NOT_FOUND", path: ["r0", "m10", "assignees", "totalCount"] },
              ]
            : [{ message: "GitHub returned an error without a field path" }],
      });
    });
    const refs = fixtures.map((_, index) => `acme/app#${index + 1}`);
    const call = (headers: HeadersInit) =>
      worker.fetch(
        new Request("https://prhub.test/prs/states", {
          method: "POST",
          headers,
          body: JSON.stringify({ refs }),
        }),
        workerEnv,
        createExecutionContext(),
      );
    const refused = hosted ? { ...caller, "X-PRHub-User-Id": "4343" } : {};
    expect((await call(new Headers(refused))).status).toBe(hosted ? 403 : 401);
    expect(indexNames).toEqual([]);

    const response = await call(new Headers(caller));
    expect(response.status).toBe(200);
    const body = await response.json<{
      states: Record<string, Record<string, unknown>>;
      unanswered: string[];
    }>();
    expect(body.unanswered).toEqual([]);
    const metadata = (state: Record<string, unknown>) =>
      Object.fromEntries(
        Object.entries(state).filter(([key]) =>
          ["author", "author_type", "assignees"].includes(key),
        ),
      );
    expect(refs.map((ref) => metadata(body.states[ref]))).toEqual(fixtures.map(({ wire }) => wire));
    expect(graphqlQueries).toHaveLength(1);
    expect(graphqlQueries[0]).toMatch(/m10: pullRequest\(number: 11\) \{ \.\.\.StateMetadata \}/);
    expect(graphqlQueries[0]).toMatch(/author \{ __typename \}/);
    expect(graphqlQueries[0]).toContain(
      "assignees(first: 20) { totalCount nodes { login } pageInfo { hasNextPage } }",
    );

    const ambiguous = await call(new Headers(caller));
    expect(ambiguous.status).toBe(200);
    const ambiguousBody = await ambiguous.json<typeof body>();
    expect(refs.map((ref) => metadata(ambiguousBody.states[ref]))).toEqual(
      fixtures.map(({ wire }) => ({ author: wire.author })),
    );
    expect(indexNames).toEqual(Array(2).fill(hosted ? `user:${account.userId}` : login));
  },
);
