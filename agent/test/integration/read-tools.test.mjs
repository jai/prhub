// Ask's read tools on disk: real git in temporary folders, and the hook following real symlinks.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import {
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  statSync,
  symlinkSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { onTestFinished, test } from "vitest";
import { readOnlyHooks, readTools, runGit } from "../../read-tools.mjs";
import { gitEnv } from "../../vet.mjs";

// Setup Git with the same isolated environment as the tool, independent of the operator's config.
const gitFree = gitEnv();

function temporaryRoot() {
  const root = mkdtempSync(`${tmpdir()}/ask-`);
  onTestFinished(() => rmSync(root, { recursive: true, force: true }));
  return root;
}

async function decide(hooks, tool_name, tool_input) {
  const output = await hooks[0].hooks[0]({ tool_name, tool_input });
  return output.hookSpecificOutput?.permissionDecision ?? "allow";
}

test("the hook follows symlinks on disk: reads stay in the checkout and the clones", async () => {
  const root = temporaryRoot();
  const cwd = `${root}/acme/api/7`;
  const clones = `${root}/.clones`;
  mkdirSync(cwd, { recursive: true });
  mkdirSync(`${clones}/acme/actions`, { recursive: true });
  symlinkSync("/etc", `${cwd}/out`);
  const hooks = readOnlyHooks(cwd, clones);
  assert.equal(await decide(hooks, "Read", { file_path: `${cwd}/src/a.ts` }), "allow");
  assert.equal(
    await decide(hooks, "Read", { file_path: `${clones}/acme/actions/action.yml` }),
    "allow",
  );
  assert.equal(
    await decide(hooks, "Grep", { pattern: "x", path: `${clones}/acme/actions` }),
    "allow",
  );
  assert.equal(await decide(hooks, "Read", { file_path: "/proc/self/environ" }), "deny");
  assert.equal(
    await decide(hooks, "Read", { file_path: `${cwd}/out/passwd` }),
    "deny",
    "a symlink out is outside",
  );
});

test("the git tool runs a read in the checkout, refuses a write itself, and keeps no token in what it says", async () => {
  const root = temporaryRoot();
  const cwd = `${root}/acme/api/7`;
  mkdirSync(cwd, { recursive: true });
  const run = (...args) => execFileSync("git", ["-C", cwd, ...args], { env: gitFree });
  run("init", "-q");
  writeFileSync(`${cwd}/a.txt`, "secret-token-value\n");
  run("add", "a.txt");
  run("-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "first");
  const server = readTools({
    prDir: cwd,
    prRepo: "acme/api",
    clones: `${root}/.clones`,
    scope: root,
    token: null,
    locked: (_, f) => f(),
  });
  const git = server.instance._registeredTools?.git ?? null;
  assert.ok(git, "git is offered without a token");
  assert.equal(
    server.instance._registeredTools.github_api,
    undefined,
    "no API without a read-only token",
  );
  for (const name of ["draft_review", "github_act", "linear_act"]) {
    assert.ok(server.instance._registeredTools[name], `${name} is offered without a token`);
  }
  const linearActDesc = server.instance._registeredTools.linear_act.description;
  assert.match(linearActDesc, /proactively/i);
  assert.match(linearActDesc, /delegated agent or assignee/i);
  assert.match(linearActDesc, /after checking relevant accessible repos/i);
  assert.match(linearActDesc, /never ask permission in prose/i);
  assert.match(linearActDesc, /post: true/i);
  assert.doesNotMatch(linearActDesc, /Only when the reviewer asked for it/i);
  assert.doesNotMatch(linearActDesc, /unknown outside the repo/i);
  const draftReviewDesc = server.instance._registeredTools.draft_review.description;
  assert.match(draftReviewDesc, /Never call draft_review when the reviewer asks you to submit/i);
  const githubActDesc = server.instance._registeredTools.github_act.description;
  assert.match(githubActDesc, /REQUEST_CHANGES/);
  assert.match(githubActDesc, /label_add/);
  assert.match(githubActDesc, /pending_submit/);
  // jai/prhub#222: comments that go together go in one review, not as `line`s that each notify the author.
  assert.match(
    githubActDesc,
    /Several inline comments, or comments that go with a review, go in one review's "comments"/,
  );
  for (const name of ["linear_issue", "linear_search", "linear_api"]) {
    assert.equal(server.instance._registeredTools[name], undefined, `${name} needs the Worker`);
  }
  const asked = [];
  const githubCalls = [];
  const reading = readTools({
    prDir: cwd,
    prRepo: "acme/api",
    clones: `${root}/.clones`,
    scope: root,
    token: null,
    locked: (_, f) => f(),
    askWorker: async (one, channel) => {
      asked.push({ one, channel });
      return { text: "ENG-12: Retry uploads twice", isError: false };
    },
    askGitHub: async (one, channel) => {
      githubCalls.push({ one, channel });
      return {
        text: "Requested changes on GitHub: https://github.com/acme/api/pull/7#pullrequestreview-1",
        isError: false,
      };
    },
  }).instance._registeredTools;
  const issue = await (reading.linear_issue.handler ?? reading.linear_issue.callback)(
    { key: "eng-12" },
    {},
  );
  assert.equal(issue.content[0].text, "ENG-12: Retry uploads twice");
  await (reading.linear_search.handler ?? reading.linear_search.callback)({ text: "retry" }, {});
  await (reading.linear_api.handler ?? reading.linear_api.callback)(
    { query: "mutation { __typename }" },
    {},
  );
  await (reading.github_act.handler ?? reading.github_act.callback)(
    { action: { kind: "review", event: "REQUEST_CHANGES", body: "Fix null check." } },
    {},
  );
  await (reading.github_api.handler ?? reading.github_api.callback)(
    { method: "POST", path: "/repos/acme/api/pulls/7/reviews", body: { event: "REQUEST_CHANGES" } },
    {},
  );
  assert.deepEqual(asked, [
    { channel: "linear", one: { tool: "issue", key: "ENG-12" } },
    { channel: "linear", one: { tool: "search", text: "retry" } },
    { channel: "linear", one: { tool: "graphql", query: "mutation { __typename }" } },
  ]);
  assert.deepEqual(githubCalls, [
    {
      channel: "github_act",
      one: { action: { kind: "review", event: "REQUEST_CHANGES", body: "Fix null check." } },
    },
    {
      channel: "github",
      one: {
        method: "POST",
        path: "/repos/acme/api/pulls/7/reviews",
        body: { event: "REQUEST_CHANGES" },
      },
    },
  ]);
  const call = (args) => (git.handler ?? git.callback)(args, {});
  const log = await call({ args: ["log", "--format=%s"] });
  assert.equal(log.content[0].text.trim(), "first");
  const push = await call({ args: ["push", "origin", "HEAD"] });
  assert.equal(push.isError, true);
  const withToken = readTools({
    prDir: cwd,
    prRepo: "acme/api",
    clones: `${root}/.clones`,
    scope: root,
    token: "secret-token-value",
    locked: (_, f) => f(),
  });
  const show = await (
    withToken.instance._registeredTools.git.handler ??
    withToken.instance._registeredTools.git.callback
  )({ args: ["show", "HEAD:a.txt"] }, {});
  assert.equal(show.content[0].text.trim(), "[redacted]");
});

/** A scope with the PR's checkout, a committed file and a committed symlink out, and the git tool on it. */
function scopeWithLink() {
  const root = temporaryRoot();
  const cwd = `${root}/acme/api/7`;
  mkdirSync(cwd, { recursive: true });
  const run = (...args) => execFileSync("git", ["-C", cwd, ...args], { env: gitFree });
  run("init", "-q");
  writeFileSync(`${cwd}/a.txt`, "one\n");
  symlinkSync("/etc/hosts", `${cwd}/link`);
  symlinkSync("/etc", `${cwd}/dir`);
  run("add", "a.txt", "link", "dir");
  run("-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "first");
  const server = readTools({
    prDir: cwd,
    prRepo: "acme/api",
    clones: `${root}/.clones`,
    scope: root,
    token: null,
    locked: (_, f) => f(),
  });
  const git = server.instance._registeredTools.git;
  return { root, cwd, call: (args, repo) => (git.handler ?? git.callback)({ args, repo }, {}) };
}

// blame's file options (-S, --ignore-revs-file) are refused by vetGit: test/unit/vet.test.mjs.
test("a committed symlink out of the repo is refused before git runs", async () => {
  const { call } = scopeWithLink();
  for (const args of [
    ["blame", "--", "link"],
    ["log", "--", "dir/hosts"],
    ["diff", "link"],
  ]) {
    const answer = await call(args);
    assert.equal(answer.isError, true, JSON.stringify(args));
    assert.doesNotMatch(answer.content[0].text, /localhost|bad graft/, JSON.stringify(args));
  }
  const fine = await call(["blame", "--", "a.txt"]);
  assert.equal(fine.isError, false);
});

test("git has an empty stdin, so a command that would read it ends at once", async () => {
  const { cwd } = scopeWithLink();
  const answer = await runGit(cwd, ["shortlog"], null, 10_000);
  assert.equal(answer.ok, true);
});

// The exploits (WRITERS) are refused by vetGit before git runs: test/unit/vet.test.mjs.
test("no allowed command changes .git/config", async () => {
  const { cwd, call } = scopeWithLink();
  const config = `${cwd}/.git/config`;
  const before = readFileSync(config, "utf8");
  const allowed = [
    ["log", "--pretty", "-1"],
    ["log", "--oneline", "-n", "5", "--stat"],
    ["show", "--abbrev", "HEAD"],
    ["diff", "-U5"],
    ["diff", "--abbrev", "--stat"],
    ["grep", "-n", "one"],
    ["blame", "--", "a.txt"],
    ["shortlog", "-s", "HEAD"],
    ["describe", "--always", "--abbrev=8"],
    ["rev-parse", "--short", "HEAD"],
    ["rev-list", "--count", "HEAD"],
    ["ls-files", "--stage"],
    ["ls-tree", "-r", "--abbrev", "HEAD"],
    ["cat-file", "-p", "HEAD"],
    ["for-each-ref", "--format=%(refname)"],
    ["name-rev", "HEAD"],
    ["merge-base", "--all", "HEAD", "HEAD"],
  ];
  for (const args of allowed) {
    const answer = await call(args);
    assert.equal(answer.isError, false, `${JSON.stringify(args)}: ${answer.content[0].text}`);
    assert.equal(readFileSync(config, "utf8"), before, JSON.stringify(args));
  }
});

test("a repo config that names a program runs nothing: every git call overrides it", async () => {
  const { cwd, call } = scopeWithLink();
  const marker = `${cwd}/../ran`;
  writeFileSync(
    `${cwd}/.git/config`,
    `${readFileSync(`${cwd}/.git/config`, "utf8")}
[core]
\tfsmonitor = "touch ${marker}"
\tpager = "touch ${marker}"
[diff]
\texternal = "touch ${marker}"
`,
  );
  writeFileSync(`${cwd}/a.txt`, "changed\n");
  for (const args of [["diff"], ["log", "-p", "-1"], ["show"], ["grep", "x"]]) {
    const answer = await call(args);
    // grep exits 1 when no match exists; all other reads must actually succeed.
    if (args[0] !== "grep") {
      assert.equal(answer.isError, false, answer.content[0].text);
    }
  }
  assert.throws(
    () => statSync(marker),
    { code: "ENOENT" },
    "no program from the repo's config ran",
  );
});

test("readTools in check mode exposes strictly read-only git and GET-only github_api with zero write or Linear tools", async () => {
  const { root, cwd } = scopeWithLink();
  const githubCalls = [];
  const server = readTools({
    prDir: cwd,
    prRepo: "acme/api",
    clones: `${root}/.clones`,
    scope: root,
    token: null,
    locked: (_, f) => f(),
    askGitHub: async (payload, channel) => {
      githubCalls.push({ payload, channel });
      return { text: "HTTP 200\n[]", isError: false };
    },
    mode: "check",
  });
  const registered = Object.keys(server.instance._registeredTools).sort();
  assert.deepEqual(registered, ["git", "github_api"]);
  const githubApi = server.instance._registeredTools.github_api;
  const invoke = (args) => (githubApi.handler ?? githubApi.callback)(args, {});
  const refused = await invoke({ method: "POST", path: "/repos/acme/api/pulls/7/reviews" });
  assert.equal(refused.isError, true);
  assert.equal(githubCalls.length, 0);
  const ok = await invoke({ path: "/repos/acme/api/pulls/7/comments" });
  assert.equal(ok.isError, false);
  assert.equal(githubCalls.length, 1);
});

test("readTools with autoApprove omits draft_review and defaults linear_act to immediate Worker posting", async () => {
  const { root, cwd } = scopeWithLink();
  const linearCalls = [];
  const proposed = [];
  const server = readTools({
    prDir: cwd,
    prRepo: "acme/api",
    clones: `${root}/.clones`,
    scope: root,
    token: null,
    locked: (_, f) => f(),
    onLinear: (item) => proposed.push(item),
    askWorker: async (payload, channel) => {
      linearCalls.push({ payload, channel });
      return {
        text: "Posted comment on ENG-12: https://linear.app/acme/issue/ENG-12#c9",
        isError: false,
      };
    },
    autoApprove: true,
  });
  const tools = server.instance._registeredTools;
  assert.equal(tools.draft_review, undefined, "draft_review omitted when autoApprove is true");
  assert.ok(tools.github_act, "github_act stays available");
  assert.ok(tools.linear_act, "linear_act stays available");
  assert.match(tools.linear_act.description, /Auto-approve is ON/);

  const linearInvoke = tools.linear_act.handler ?? tools.linear_act.callback;
  const result = await linearInvoke({ issue: "eng-12", body: "@Octbot check retry" }, {});
  assert.equal(result.isError, false);
  assert.match(result.content[0].text, /Posted comment on ENG-12/);
  assert.equal(proposed.length, 0);
  assert.deepEqual(linearCalls, [
    {
      channel: "linear",
      payload: { tool: "comment", issue: "ENG-12", body: "@Octbot check retry" },
    },
  ]);

  const draftOnlyServer = readTools({
    prDir: cwd,
    prRepo: "acme/api",
    clones: `${root}/.clones`,
    scope: root,
    token: null,
    locked: (_, f) => f(),
    autoApprove: true,
    includeDraftReview: true,
  });
  assert.ok(
    draftOnlyServer.instance._registeredTools.draft_review,
    "draft_review stays available when includeDraftReview is explicitly true",
  );
});
