import assert from "node:assert/strict";
import { test } from "vitest";
import type { Env } from "../../src/env.ts";
import { featureKitRoute } from "../../src/feedback-proxy.ts";

/** What FeedbackKit was asked, through a fake service binding. */
function feedbackKit() {
  const asked: { method: string; url: string; body: string; headers: Headers }[] = [];
  const binding = {
    async fetch(url: string, init: RequestInit): Promise<Response> {
      asked.push({
        method: init.method ?? "GET",
        url,
        body: typeof init.body === "string" ? init.body : "",
        headers: new Headers(init.headers),
      });
      return Response.json({ id: "chat_1", messages: [] });
    },
  };
  const env = {
    FEEDBACKKIT: binding,
    FEEDBACKKIT_APP: "prhub",
    FEEDBACKKIT_TOKEN: "caller",
    GITHUB_LOGIN: "octocat",
  } as unknown as Env;
  return { asked, env };
}

test("Rename… goes through: a PATCH reaches FeedbackKit with its new name, as the checked person", async () => {
  const { asked, env } = feedbackKit();
  const request = new Request("https://prhub.example.com/feedback/chat_1", {
    method: "PATCH",
    body: JSON.stringify({ title: "Sync button" }),
  });
  const answer = await featureKitRoute("/feedback/chat_1", request, env);
  assert.equal(answer.status, 200);
  assert.equal(asked.length, 1);
  assert.equal(asked[0].method, "PATCH");
  assert.equal(asked[0].url, "https://featurekit/feedback/chat_1");
  assert.deepEqual(JSON.parse(asked[0].body), { title: "Sync button" });
  assert.equal(asked[0].headers.get("X-FeedbackKit-Login"), "octocat");
  assert.equal(asked[0].headers.get("X-FeedbackKit-App"), "prhub");
});

test("a message's POST keeps its body, and a read or a delete carries none", async () => {
  for (const [method, body] of [
    ["POST", '{"text":"Bigger clock"}'],
    ["GET", ""],
    ["DELETE", ""],
  ] as const) {
    const { asked, env } = feedbackKit();
    const request = new Request("https://prhub.example.com/feedback/chat_1", {
      method,
      body: body === "" ? undefined : body,
    });
    await featureKitRoute("/feedback/chat_1", request, env);
    assert.equal(asked[0].method, method);
    assert.equal(asked[0].body, body);
  }
});
