import { describe, expect, it } from "vitest";
import { NO_AI } from "../../src/account-core.ts";
import type { AccountApi } from "../../src/account-of.ts";
import type { Env } from "../../src/env.ts";
import { authenticateService, publicHostedRoute, servicePrincipal } from "../../src/hosted.ts";
import { APP, hostedWorld, ORIGIN } from "../support/hosted-world.ts";

function fakeEnv(serviceToken?: string, serviceUserId: string | null = "4242"): Env {
  return {
    GITHUB_TOKEN: "",
    SERVICE_TOKEN: serviceToken,
    SERVICE_USER_ID: serviceUserId ?? undefined,
    SUBSCRIPTION_LOGINS: "viewer",
    CLAUDE_CODE_OAUTH_TOKEN: "sub-tok",
  } as unknown as Env;
}

function fakeServices(result: Awaited<ReturnType<AccountApi["accessToken"]>>) {
  return {
    account: () =>
      ({
        accessToken: async () => result,
      }) as unknown as AccountApi,
  };
}

describe("servicePrincipal", () => {
  function serviceRequest(userId: string, token = "right"): Request {
    return new Request(`${ORIGIN}/prs`, {
      headers: { "X-PRHub-Service-Token": token, "X-PRHub-User-Id": userId },
    });
  }

  it("returns null when the service header is absent", () => {
    expect(servicePrincipal(new Request(`${ORIGIN}/prs`), fakeEnv("right"))).toBeNull();
  });

  it("rejects with 401 when the service token is unset or mismatched", () => {
    for (const token of [undefined, "right"]) {
      const result = servicePrincipal(serviceRequest("4242", "mismatch"), fakeEnv(token));
      expect(result && "answer" in result && result.answer.status).toBe(401);
    }
  });

  it("rejects an invalid claimed ID with 400", () => {
    const result = servicePrincipal(serviceRequest("viewer"), fakeEnv("right"));
    expect(result && "answer" in result && result.answer.status).toBe(400);
  });

  it.each([null, "viewer", "004242"])("fails closed for service account config %s", (id) => {
    const result = servicePrincipal(serviceRequest("4242"), fakeEnv("right", id));
    expect(result && "answer" in result && result.answer.status).toBe(503);
  });

  it.each(["4343", "04242"])("forbids a claim other than the configured ID (%s)", (userId) => {
    const result = servicePrincipal(serviceRequest(userId), fakeEnv("right"));
    expect(result && "answer" in result && result.answer.status).toBe(403);
  });

  it("matches the configured numeric ID after trimming configuration whitespace", () => {
    expect(servicePrincipal(serviceRequest("4242"), fakeEnv("right", " 4242 "))).toEqual({
      userId: "4242",
    });
  });
});

describe("authenticateService", () => {
  it("uses the signed-in account's grant in the delegated environment", async () => {
    const result = await authenticateService(
      "4242",
      fakeEnv("right"),
      fakeServices({
        kind: "ok",
        userId: "4242",
        login: "viewer",
        token: "github-grant",
        ai: NO_AI,
      }),
    );
    expect(result).toMatchObject({
      env: {
        SIGNED_IN_USER_ID: "4242",
        GITHUB_LOGIN: "viewer",
        GITHUB_TOKEN: "github-grant",
        CLAUDE_CODE_OAUTH_TOKEN: "sub-tok",
      },
    });
  });

  it("rejects a grant whose identity differs from the configured account", async () => {
    const result = await authenticateService(
      "4242",
      fakeEnv("right"),
      fakeServices({ kind: "ok", userId: "4343", login: "other", token: "other-grant", ai: NO_AI }),
    );
    expect("answer" in result && result.answer.status).toBe(403);
  });
});

describe("publicHostedRoute /prs/states gating", () => {
  it("returns 404 for /prs/states without X-PRHub-Service-Token or on non-POST methods", async () => {
    const world = hostedWorld();
    const unauth = await publicHostedRoute(
      new Request(`${ORIGIN}/prs/states`, { method: "POST" }),
      world.workerEnv,
      world.services,
      APP,
      () => {},
    );
    expect(unauth?.status).toBe(404);

    const wrongMethod = await publicHostedRoute(
      new Request(`${ORIGIN}/prs/states`, {
        method: "GET",
        headers: { "X-PRHub-Service-Token": "right", "X-PRHub-User-Id": "4242" },
      }),
      world.workerEnv,
      world.services,
      APP,
      () => {},
    );
    expect(wrongMethod?.status).toBe(404);

    const selfHostedOnly = await publicHostedRoute(
      new Request(`${ORIGIN}/device/pair`, {
        method: "POST",
        headers: { "X-PRHub-Service-Token": "right", "X-PRHub-User-Id": "4242" },
      }),
      world.workerEnv,
      world.services,
      APP,
      () => {},
    );
    expect(selfHostedOnly?.status).toBe(404);
  });

  it("lets service-authenticated POST /prs/states pass through to serveHosted", () => {
    const world = hostedWorld();
    const res = publicHostedRoute(
      new Request(`${ORIGIN}/prs/states`, {
        method: "POST",
        headers: { "X-PRHub-Service-Token": "right", "X-PRHub-User-Id": "4242" },
      }),
      world.workerEnv,
      world.services,
      APP,
      () => {},
    );
    expect(res).toBeNull();
  });
});
