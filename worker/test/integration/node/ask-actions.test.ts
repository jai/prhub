// End-to-end Ask direct execution over the Worker <-> container NDJSON RPC channel:
// REQUEST_CHANGES review submission (fresh and folded into pending drafts), github_api writes,
// direct Linear comment & GraphQL mutations, and preserved proposal cards.
import assert from "node:assert/strict";
import { test } from "vitest";
import type { AskInput } from "../../../src/ask-chat.ts";
import {
  askOnSubscription,
  subscriptionChat,
  type SubscriptionRecord,
} from "../../../src/ask-subscription.ts";
import type { Env } from "../../../src/env.ts";
import { type RepoFullName, repoOf, type Sha } from "../../../src/ids.ts";
import { proposalsOf } from "../../../src/linear-act.ts";
import { readLinear } from "../../../src/linear-read.ts";
import { actForAsk, executeAskGitHubAct, executeAskGitHubApi } from "../../../src/write.ts";
import { rootOf, stubFetch } from "../../support/fake-fetch.ts";
import { memoryR2 } from "../../support/memory-r2.ts";

const REPO = "acme/api" as RepoFullName;
const HEAD = "a".repeat(40) as Sha;
const GH_TOKEN = ["gh", "p_", "mockOwnerTokenForAskIntegration"].join("");
const LIN_KEY = ["lin", "_api_", "mockLinearKeyForAskIntegration"].join("");

interface RpcStep {
  channel: "github_act" | "github" | "linear";
  payload: unknown;
}

/**
 * Simulates the agent container over its NDJSON `/ask` stream + `POST /reply` RPC:
 * emits each `need` line, waits for the Worker's `POST /reply`, records the reply, and finishes with `finalAnswer`.
 */
function streamingContainer(
  steps: RpcStep[],
  buildFinal: (
    replies: { id: string; text: string; isError: boolean }[],
  ) => Record<string, unknown>,
) {
  const bodies: Record<string, unknown>[] = [];
  const replies: { id: string; text: string; isError: boolean }[] = [];
  const waiters = new Map<
    string,
    (reply: { id: string; text: string; isError: boolean }) => void
  >();
  const bytes = new TextEncoder();

  const binding = {
    idFromName: (name: string) => name,
    get: () => ({
      fetch: async (url: string, init?: RequestInit) => {
        if (url === "http://agent/reply") {
          const reply = JSON.parse(String(init?.body)) as {
            id: string;
            text: string;
            isError: boolean;
          };
          replies.push(reply);
          waiters.get(reply.id)?.(reply);
          waiters.delete(reply.id);
          return Response.json({ ok: true });
        }
        bodies.push(JSON.parse(String(init?.body)) as Record<string, unknown>);
        const stream = new ReadableStream<Uint8Array>({
          async start(controller) {
            for (const [index, step] of steps.entries()) {
              const id = `need-${index + 1}`;
              const arrived = new Promise<{ id: string; text: string; isError: boolean }>(
                (resolve) => {
                  waiters.set(id, resolve);
                },
              );
              controller.enqueue(
                bytes.encode(`${JSON.stringify({ need: { id, [step.channel]: step.payload } })}\n`),
              );
              await arrived;
            }
            controller.enqueue(bytes.encode(JSON.stringify(buildFinal(replies))));
            controller.close();
          },
        });
        return new Response(stream, { headers: { "content-type": "application/x-ndjson" } });
      },
    }),
  };
  return { binding, bodies, replies };
}

function makeServices(env: Env, head = HEAD) {
  return {
    system: async () => "sys",
    grant: async () => ({ token: "read-only-token", repos: [repoOf("acme/api")] }),
    diff: async () => "diff --git a/src/client.ts b/src/client.ts",
    budgetUsd: 5,
    readOnly: true,
    doing: () => {},
    act: (action: unknown) => actForAsk(REPO, 7, action, env, head),
    githubAct: (asked: unknown) => executeAskGitHubAct(REPO, 7, asked, head, env),
    githubApi: (asked: unknown) => executeAskGitHubApi(asked, env),
    linearRead: (asked: unknown) => readLinear(asked, env),
    linear: (raw: unknown[]) => proposalsOf(raw, async () => ["ENG-12"], env),
  };
}

test("direct REQUEST_CHANGES folds pending draft comments, returns live GitHub URL, and emits no draft card", async () => {
  const githubCalls = stubFetch((asked) => {
    if (!asked.graphql && asked.method === "POST" && asked.url.endsWith("/pulls/7/reviews")) {
      return Response.json(
        {
          message: "Unprocessable Entity",
          errors: ["User can only have one pending review per pull request"],
        },
        { status: 422 },
      );
    }
    const root = rootOf(asked.graphql!);
    if (root === "repository") {
      return Response.json({
        data: {
          repository: {
            pullRequest: {
              id: "PR_kwDOAcme7",
              reviews: {
                nodes: [
                  {
                    id: "PRR_pending_1",
                    viewerDidAuthor: true,
                    comments: {
                      nodes: [
                        { id: "C1", path: "src/a.ts", line: 10, body: "Draft 1" },
                        { id: "C2", path: "src/b.ts", line: 20, body: "Draft 2" },
                        { id: "C3", path: "src/c.ts", line: 30, body: "Draft 3" },
                      ],
                    },
                  },
                ],
              },
            },
          },
        },
      });
    }
    if (root === "addPullRequestReviewThread") {
      return Response.json({ data: { addPullRequestReviewThread: { thread: { id: "T4" } } } });
    }
    return Response.json({
      data: {
        submitPullRequestReview: {
          pullRequestReview: {
            id: "PRR_pending_1",
            url: "https://github.com/acme/api/pull/7#pullrequestreview-555",
          },
        },
      },
    });
  });

  const container = streamingContainer(
    [
      {
        channel: "github_act",
        payload: {
          action: {
            kind: "review",
            event: "REQUEST_CHANGES",
            body: "Fail loudly in the constructor instead of returning false.",
            comments: [
              { path: "src/client.ts", line: 95, side: "RIGHT", body: "Throw on missing config." },
            ],
          },
        },
      },
    ],
    (replies) => ({
      subtype: "success",
      text: replies[0]?.text ?? "",
      session: "s1",
      entries: [],
      model: "claude-opus-5-5",
      costUsd: 0.01,
    }),
  );

  const r2 = memoryR2();
  const env = {
    DIFFS: r2,
    AGENT: container.binding,
    CLAUDE_CODE_OAUTH_TOKEN: "oat",
    GITHUB_TOKEN: GH_TOKEN,
  } as unknown as Env;

  const input: AskInput = {
    question: "Request changes on this PR: fail loudly in the constructor.",
    head: HEAD,
    anchor: null,
  };
  await askOnSubscription(
    REPO,
    7,
    input,
    { model: "claude-opus-5-5", effort: "medium" },
    env,
    makeServices(env),
  );

  assert.equal(container.bodies[0]?.githubWrite, true);
  assert.equal(container.replies[0]?.isError, false);
  assert.equal(
    container.replies[0]?.text,
    "Requested changes on GitHub: https://github.com/acme/api/pull/7#pullrequestreview-555",
  );
  assert.equal(githubCalls.length, 4, "REST 422 -> fetch pending -> add thread -> submit review");

  const record = JSON.parse(r2.bodyOf(`ask/${REPO}/7.json`)!) as SubscriptionRecord;
  const chat = subscriptionChat(record, Date.now());
  const reply = chat.messages.at(-1)!;
  assert.equal(reply.draft, undefined, "no confirmation card bounced back");
  assert.match(reply.text, /https:\/\/github\.com\/acme\/api\/pull\/7#pullrequestreview-555/);
});

test("live github_api writes, labels, and direct Linear comment/GraphQL mutations execute end to end without leaking secrets", async () => {
  const seen: { method: string; url: string; body: string | null }[] = [];
  stubFetch((asked) => {
    seen.push({ method: asked.method, url: asked.url, body: asked.body });
    if (asked.url === "https://api.linear.app/graphql") {
      if (asked.graphql?.operation === "PRHubUsers") {
        return Response.json({
          data: {
            users: {
              nodes: [
                {
                  name: "Octo Bot",
                  displayName: "octobot",
                  url: "https://linear.app/acme/profiles/octobot",
                  active: true,
                  app: true,
                },
              ],
              pageInfo: { hasNextPage: false, endCursor: null },
            },
          },
        });
      }
      if (asked.graphql?.operation === "PRHubComment") {
        return Response.json({
          data: {
            commentCreate: {
              success: true,
              comment: {
                id: "lc-1",
                url: "https://linear.app/acme/issue/OPS-9#comment-1",
                agentSession: null,
              },
            },
          },
        });
      }
      return Response.json({ data: { issueUpdate: { success: true } } });
    }
    if (asked.method === "GET" && asked.url.endsWith("/labels/needs-changes")) {
      return Response.json({ name: "needs-changes", color: "d73a4a" }, { status: 200 });
    }
    if (asked.method === "POST" && asked.url.endsWith("/issues/7/labels")) {
      return Response.json([{ name: "needs-changes" }], { status: 200 });
    }
    if (asked.method === "POST" && asked.url.endsWith("/repos/acme/other/issues/42/comments")) {
      return Response.json(
        { html_url: "https://github.com/acme/other/issues/42#issuecomment-7", leak: GH_TOKEN },
        { status: 201 },
      );
    }
    return Response.json({}, { status: 200 });
  });

  const container = streamingContainer(
    [
      { channel: "github_act", payload: { action: { kind: "label_add", name: "needs-changes" } } },
      {
        channel: "github",
        payload: {
          method: "POST",
          path: "/repos/acme/other/issues/42/comments",
          body: { body: "Blocked on acme/api#7." },
        },
      },
      {
        channel: "linear",
        payload: { tool: "comment", issue: "OPS-9", body: "@Octbot update the client check" },
      },
      {
        channel: "linear",
        payload: {
          tool: "graphql",
          query: "mutation Move($id: String!) { issueUpdate(id: $id, input: {}) { success } }",
          variables: { id: "OPS-9" },
        },
      },
    ],
    (replies) => ({
      subtype: "success",
      text: replies.map((one) => one.text).join("\n"),
      session: "s2",
      entries: [],
      model: "claude-opus-5-5",
      costUsd: 0.02,
    }),
  );

  const r2 = memoryR2();
  const env = {
    DIFFS: r2,
    AGENT: container.binding,
    CLAUDE_CODE_OAUTH_TOKEN: "oat",
    GITHUB_TOKEN: GH_TOKEN,
    LINEAR_API_KEY: LIN_KEY,
  } as unknown as Env;

  await askOnSubscription(
    REPO,
    7,
    {
      question: "Label this PR, comment on acme/other#42, and update OPS-9.",
      head: HEAD,
      anchor: null,
    },
    { model: "claude-opus-5-5", effort: "medium" },
    env,
    makeServices(env),
  );

  assert.equal(
    container.replies.every((one) => !one.isError),
    true,
  );
  assert.match(container.replies[0].text, /Added label "needs-changes" on GitHub/);
  assert.match(container.replies[1].text, /issuecomment-7/);
  assert.equal(container.replies[1].text.includes(GH_TOKEN), false, "GitHub token scrubbed");
  assert.match(
    container.replies[2].text,
    /Posted comment on OPS-9: https:\/\/linear\.app\/acme\/issue\/OPS-9#comment-1/,
  );
  assert.match(container.replies[3].text, /"issueUpdate":\{"success":true\}/);
  assert.equal(JSON.stringify(container.replies).includes(LIN_KEY), false, "Linear key scrubbed");
  assert.ok(seen.some((call) => call.url.endsWith("/repos/acme/other/issues/42/comments")));
});

test("unrequested suggestions still render draft review and Linear proposal cards cleanly", async () => {
  stubFetch((asked) => {
    if (
      asked.url === "https://api.linear.app/graphql" &&
      asked.graphql?.operation === "PRHubUsers"
    ) {
      return Response.json({
        data: {
          users: {
            nodes: [
              {
                name: "Octo Bot",
                displayName: "octobot",
                url: "https://linear.app/acme/profiles/octobot",
                active: true,
                app: true,
              },
            ],
            pageInfo: { hasNextPage: false, endCursor: null },
          },
        },
      });
    }
    return Response.json({}, { status: 200 });
  });

  const container = streamingContainer([], () => ({
    subtype: "success",
    text: "Suggested draft review and follow-up question.",
    draft: {
      event: "REQUEST_CHANGES",
      body: "Draft review text.",
      comments: [{ path: "src/client.ts", line: 95, side: "RIGHT", body: "Draft note." }],
    },
    linear: [{ issue: "ENG-12", body: "@Octbot should this fail closed?" }],
    session: "s3",
    entries: [],
    model: "claude-opus-5-5",
    costUsd: 0.01,
  }));

  const r2 = memoryR2();
  const env = {
    DIFFS: r2,
    AGENT: container.binding,
    CLAUDE_CODE_OAUTH_TOKEN: "oat",
    GITHUB_TOKEN: GH_TOKEN,
    LINEAR_API_KEY: LIN_KEY,
  } as unknown as Env;

  await askOnSubscription(
    REPO,
    7,
    { question: "Draft a review for me to edit first.", head: HEAD, anchor: null },
    { model: "claude-opus-5-5", effort: "medium" },
    env,
    makeServices(env),
  );

  const record = JSON.parse(r2.bodyOf(`ask/${REPO}/7.json`)!) as SubscriptionRecord;
  const chat = subscriptionChat(record, Date.now());
  const reply = chat.messages.at(-1)!;
  assert.equal(reply.draft?.event, "REQUEST_CHANGES");
  assert.equal(reply.draft?.comments.length, 1);
  assert.equal(reply.linear?.[0]?.state, "proposed");
  assert.equal(reply.linear?.[0]?.issue, "ENG-12");
});

test("autoApprove: true forwards autoApprove to container, executes Linear comment directly, and omits confirmation cards", async () => {
  const linearCalls = stubFetch((asked) => {
    if (asked.url === "https://api.linear.app/graphql") {
      if (asked.graphql?.operation === "PRHubUsers") {
        return Response.json({
          data: {
            users: {
              nodes: [
                {
                  name: "Octo Bot",
                  displayName: "octobot",
                  url: "https://linear.app/acme/profiles/octobot",
                  active: true,
                  app: true,
                },
              ],
              pageInfo: { hasNextPage: false, endCursor: null },
            },
          },
        });
      }
      if (asked.graphql?.operation === "PRHubIssueId") {
        return Response.json({ data: { issue: { id: "issue-eng-12" } } });
      }
      if (asked.graphql?.operation === "PRHubComment") {
        return Response.json({
          data: {
            commentCreate: {
              success: true,
              comment: {
                id: "comment-auto-1",
                url: "https://linear.app/acme/issue/ENG-12#comment-auto-1",
              },
            },
          },
        });
      }
      if (asked.graphql?.operation === "PRHubCommentSessions") {
        return Response.json({ data: { agentSessions: { nodes: [] } } });
      }
    }
    return Response.json({}, { status: 200 });
  });

  const container = streamingContainer(
    [
      {
        channel: "linear",
        payload: { tool: "comment", issue: "ENG-12", body: "@Octbot please update the retry test" },
      },
    ],
    (replies) => ({
      subtype: "success",
      text: `Posted on ENG-12: ${replies[0]?.text}`,
      session: "s-auto",
      entries: [],
      model: "claude-sonnet-5-5",
      costUsd: 0.01,
    }),
  );

  const r2 = memoryR2();
  const env = {
    DIFFS: r2,
    AGENT: container.binding,
    CLAUDE_CODE_OAUTH_TOKEN: "oat",
    GITHUB_TOKEN: GH_TOKEN,
    LINEAR_API_KEY: LIN_KEY,
  } as unknown as Env;

  await askOnSubscription(
    REPO,
    7,
    {
      question: "Ask @Octbot on ENG-12 to update the retry test",
      head: HEAD,
      anchor: null,
      autoApprove: true,
    },
    { model: "claude-sonnet-5-5", effort: "medium" },
    env,
    makeServices(env),
  );

  assert.equal(container.bodies[0].autoApprove, true);
  assert.equal(container.bodies[0].allowDraftReview, undefined);
  assert.equal(
    linearCalls.some((call) => call.graphql?.operation === "PRHubComment"),
    true,
    "Linear comment was posted immediately",
  );
  const record = JSON.parse(r2.bodyOf(`ask/${REPO}/7.json`)!) as SubscriptionRecord;
  const reply = subscriptionChat(record, Date.now()).messages.at(-1)!;
  assert.match(reply.text, /https:\/\/linear\.app\/acme\/issue\/ENG-12#comment-auto-1/);
  assert.equal(reply.draft, undefined, "no review confirmation card emitted");
  assert.equal(reply.linear, undefined, "no Linear confirmation card emitted");
});
