// The AI container (docs/api.md, "AI on a subscription"): Claude Agent SDK runs, signed in with the Worker's
// CLAUDE_CODE_OAUTH_TOKEN. The Worker is its only caller; nothing here reaches R2 or keeps state between runs.
import { execFile } from "node:child_process";
import { existsSync, mkdirSync, rmSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { promisify } from "node:util";
import { InMemorySessionStore, query } from "@anthropic-ai/claude-agent-sdk";
import {
  activityOf,
  askAnswer,
  checkAnswer,
  COMPARE_DIFF_FILE,
  createLocks,
  createNeeds,
  DIFF_FILE,
  grantedRepos,
  parseBody,
  runAnswer,
  scrub,
  SeededStore,
  turnKeeper,
  vetQuestion,
} from "./ask-core.mjs";
import {
  CHECK_TOOLS,
  checkReadOnlyHooks,
  checkToolNames,
  lockConfig,
  readOnlyHooks,
  readToolNames,
  readTools,
  SERVER,
  WEB_TOOLS,
} from "./read-tools.mjs";
import { accountEnv } from "./replies.mjs";
import { authArgs, gitEnv, SAFE_GIT } from "./vet.mjs";

const exec = promisify(execFile);

const PORT = process.env.PORT === "0" ? 0 : Number(process.env.PORT) || 8080;

/** One structured answer: `{system, prompt, model, effort, schema}` in, the parsed output and what it spent out. */
async function run({ system, prompt, model, effort, schema, account }) {
  let result = null;
  for await (const message of query({
    prompt,
    options: {
      systemPrompt: system,
      model,
      effort,
      tools: [],
      settingSources: [],
      maxTurns: 3,
      sessionStore: new InMemorySessionStore(),
      env: accountEnv(account),
      outputFormat: { type: "json_schema", schema },
    },
  })) {
    if (message.type === "result") {
      result = message;
    }
  }
  if (!result) {
    throw new Error("The agent ended without a result.");
  }
  return runAnswer(result, model);
}

/**
 * Read only, and no shell: Read, Grep and Glob, the read tools of `read-tools.mjs` (git, and with a read-only token
 * clone_repo and github_api), which this process runs, and the web, WebSearch and WebFetch, for docs, changelogs and
 * issues. Nothing a repo says can run a command beside this container's token, and no tool reads the tokens. What the
 * agent read can leave by a WebFetch URL: open by Jai's choice (`readOnlyHooks`).
 */
const ASK_TOOLS = [...CHECK_TOOLS, ...WEB_TOOLS];
const CHECK_MAX_TURNS = 30;
const WORK = "/home/agent/work";

/** Git's own words on a failure, never the command line: that carries the token's header. */
async function git(step, args, options = {}) {
  try {
    return await exec("git", [...SAFE_GIT, ...args], { env: gitEnv(), ...options });
  } catch (error) {
    const said =
      String(error?.stderr ?? "")
        .trim()
        .split("\n")
        .pop() || `exit ${error?.code ?? "?"}`;
    throw new Error(`git ${step} failed: ${said}`);
  }
}

/** One checkout at a time per directory: a second question on the same PR waits for the first's checkout. */
const locked = createLocks();

/** PR `number` of `repo` at `head`, in `dir`: one person's own (`scope`) for that PR. The token rides one command's header and is never written to disk. */
async function checkout(dir, repo, head, token) {
  const auth = authArgs(token);
  if (!existsSync(`${dir}/.git`)) {
    await git("init", ["init", "-q", dir]);
    await git("remote", ["-C", dir, "remote", "add", "origin", `https://github.com/${repo}.git`]);
  }
  await git("fetch", ["-C", dir, ...auth, "fetch", "-q", "--depth=50", "origin", head], {
    timeout: 300_000,
  });
  await git("checkout", ["-C", dir, "checkout", "-q", "--force", "--detach", head]);
  lockConfig(dir);
  return dir;
}

function placeDiff(dir, diff, compareDiff = null) {
  // A PR can commit either name as a symlink: whatever is there goes first, and each write makes a new file only.
  rmSync(`${dir}/${DIFF_FILE}`, { force: true, recursive: true });
  rmSync(`${dir}/${COMPARE_DIFF_FILE}`, { force: true, recursive: true });
  writeFileSync(`${dir}/${DIFF_FILE}`, diff ?? "", { flag: "wx" });
  if (typeof compareDiff === "string" && compareDiff.length > 0) {
    writeFileSync(`${dir}/${COMPARE_DIFF_FILE}`, compareDiff, { flag: "wx" });
  }
  writeFileSync(`${dir}/.git/info/exclude`, `${DIFF_FILE}\n${COMPARE_DIFF_FILE}\n`);
}

/** One Ask turn on `repo` at `head`: the answer's text, the session, and its whole transcript for the next turn. */
async function ask(
  {
    system,
    prompt,
    model,
    effort,
    scope,
    repo,
    number,
    head,
    token,
    readOnly,
    reachable,
    diff,
    session,
    entries,
    budgetUsd,
    account,
    linearRead,
    githubWrite,
    autoApprove,
    allowDraftReview,
  },
  doing,
  askWorker = null,
) {
  const unsafe = vetQuestion({ scope, repo, number, head });
  if (unsafe) {
    throw new Error(unsafe);
  }
  // Hosted, the repos this question's token names: the only clones the agent may read. Null on a Worker of one's own.
  const granted = grantedRepos(reachable);
  const dir = `${WORK}/${scope}/${repo}/${number}`;
  // This person's other repos, cloned by clone_repo. GitHub owners never start with a dot, so no PR's checkout is here.
  const home = `${WORK}/${scope}`;
  const clones = `${home}/.clones`;
  mkdirSync(clones, { recursive: true });
  return locked(dir, async () => {
    const cwd = await checkout(dir, repo, head, token);
    placeDiff(cwd, diff);
    // Only a token the Worker vouches is read only reaches GitHub directly from the container.
    const reads = readOnly === true ? token : null;
    // Linear and live GitHub writes run in the Worker over the NDJSON `need` / `POST /reply` channel.
    const linearRpc = linearRead === true && askWorker !== null ? askWorker : null;
    const githubRpc = githubWrite === true && askWorker !== null ? askWorker : null;
    const auto = autoApprove === true;
    const includeDraftReview = !auto || allowDraftReview === true;
    const allowed = [
      ...ASK_TOOLS,
      ...readToolNames(reads !== null, linearRpc !== null, githubRpc !== null, {
        autoApprove: auto,
        includeDraftReview,
      }),
    ];
    const store = new SeededStore(session ? entries : []);
    // Drafted review cards (`draft_review`), queued fallback actions (`github_act`), and proposed Linear cards
    // (`linear_act` with `post: false`) go to the Worker with the turn's answer.
    const { kept, onDraft, onAct, onLinear } = turnKeeper();
    let result = null;
    let tools = [];
    for await (const message of query({
      prompt,
      options: {
        systemPrompt: system,
        model,
        effort,
        cwd,
        tools: ASK_TOOLS,
        allowedTools: allowed,
        permissionMode: "dontAsk",
        mcpServers: {
          [SERVER]: readTools({
            prDir: cwd,
            prRepo: repo,
            clones,
            scope: home,
            token: reads,
            locked,
            reachable: granted,
            onDraft,
            onAct,
            onLinear,
            askWorker: linearRpc,
            askGitHub: githubRpc,
            autoApprove: auto,
            includeDraftReview,
          }),
        },
        settingSources: [],
        env: accountEnv(account),
        maxTurns: 60,
        maxBudgetUsd: budgetUsd ?? undefined,
        sessionStore: store,
        hooks: {
          PreToolUse: readOnlyHooks(cwd, clones, granted, undefined, {
            autoApprove: auto,
            includeDraftReview,
          }),
        },
        resume: session ?? undefined,
      },
    })) {
      const activity = activityOf(message, { autoApprove: auto });
      if (activity !== null) {
        doing(activity);
      }
      if (message.type === "system" && message.subtype === "init") {
        tools = message.tools ?? [];
      }
      if (message.type === "result") {
        result = message;
      }
    }
    if (!result) {
      throw new Error("The agent ended without a result.");
    }
    return askAnswer({ result, tools, ...kept, entries: store.entries, model, token });
  });
}

/**
 * One strictly read-only, tool-equipped structured check on `repo` at `head` (such as `change-request-check`): checks
 * out the PR at `head`, places `.prhub-pr.diff` (and optional `.prhub-compare.diff`), gives Claude Read/Grep/Glob +
 * read-only git/clone_repo/GET-only github_api, and returns schema-validated structured JSON output.
 */
async function check(
  {
    system,
    prompt,
    model,
    effort,
    schema,
    scope,
    repo,
    number,
    head,
    token,
    readOnly,
    reachable,
    diff,
    compareDiff,
    budgetUsd,
    account,
    githubRead,
  },
  doing,
  askWorker = null,
) {
  const unsafe = vetQuestion({ scope, repo, number, head });
  if (unsafe) {
    throw new Error(unsafe);
  }
  if (!schema || typeof schema !== "object" || Array.isArray(schema)) {
    throw new Error("The check request is missing a JSON schema.");
  }
  const granted = grantedRepos(reachable);
  const dir = `${WORK}/${scope}/${repo}/${number}`;
  const home = `${WORK}/${scope}`;
  const clones = `${home}/.clones`;
  mkdirSync(clones, { recursive: true });
  return locked(dir, async () => {
    const cwd = await checkout(dir, repo, head, token);
    placeDiff(cwd, diff, compareDiff);
    const reads = readOnly === true ? token : null;
    const githubRpc = githubRead === true && askWorker !== null ? askWorker : null;
    const allowed = [
      ...CHECK_TOOLS,
      "StructuredOutput",
      ...checkToolNames(reads !== null, githubRpc !== null),
    ];
    let result = null;
    let tools = [];
    for await (const message of query({
      prompt,
      options: {
        systemPrompt: system,
        model,
        effort,
        cwd,
        tools: CHECK_TOOLS,
        allowedTools: allowed,
        permissionMode: "dontAsk",
        mcpServers: {
          [SERVER]: readTools({
            prDir: cwd,
            prRepo: repo,
            clones,
            scope: home,
            token: reads,
            locked,
            reachable: granted,
            askGitHub: githubRpc,
            mode: "check",
          }),
        },
        settingSources: [],
        env: accountEnv(account),
        maxTurns: CHECK_MAX_TURNS,
        maxBudgetUsd: budgetUsd ?? undefined,
        sessionStore: new InMemorySessionStore(),
        hooks: { PreToolUse: checkReadOnlyHooks(cwd, clones, granted) },
        outputFormat: { type: "json_schema", schema },
      },
    })) {
      const activity = activityOf(message);
      if (activity !== null) {
        doing(activity);
      }
      if (message.type === "system" && message.subtype === "init") {
        tools = message.tools ?? [];
      }
      if (message.type === "result") {
        result = message;
      }
    }
    if (!result) {
      throw new Error("The agent ended without a result.");
    }
    return checkAnswer({ result, tools, model, token });
  });
}

const ROUTES = { "/run": run, "/ask": ask, "/check": check };

/** What running turns have asked the Worker and not heard back about (`POST /reply`). */
const needs = createNeeds();

/**
 * The Worker stops an idle container with SIGTERM. Node is this container's first process, and a first process ignores
 * a signal it has no handler for, so the container never stopped: it ran on with the CLAUDE_CODE_OAUTH_TOKEN it started
 * with, whatever the Worker's secret had become since. Now it leaves, once no run is in flight.
 */
let inFlight = 0;
let leaving = false;
function leaveWhenIdle() {
  if (leaving && inFlight === 0) {
    process.exit(0);
  }
}
for (const signal of ["SIGTERM", "SIGINT"]) {
  process.on(signal, () => {
    leaving = true;
    process.send?.({ type: "leaving", inFlight });
    leaveWhenIdle();
  });
}

const server = createServer(async (request, response) => {
  response.setHeader("content-type", "application/json");
  if (request.method === "GET" && request.url === "/health") {
    response.end('{"ok":true}');
    return;
  }
  const route = ROUTES[request.url ?? ""];
  if (request.method !== "POST" || (!route && request.url !== "/reply")) {
    response.statusCode = 404;
    response.end('{"error":"not found"}');
    return;
  }
  // In flight until its answer has left: a stop asked for meanwhile waits for it.
  inFlight++;
  response.once("close", () => {
    inFlight--;
    leaveWhenIdle();
  });
  let text = "";
  for await (const chunk of request) {
    text += chunk;
  }
  const { body, error } = parseBody(text);
  if (error) {
    response.statusCode = 400;
    response.end(JSON.stringify({ error }));
    return;
  }
  if (request.url === "/reply") {
    // The Worker's answer to something a running turn asked it: that turn's tool takes it from here.
    const taken = needs.settle(body.id, body);
    response.statusCode = taken ? 200 : 404;
    response.end(JSON.stringify({ ok: taken }));
    return;
  }
  // Asked for progress, the answer is the last of its lines, and what the agent is doing comes before it.
  const inLines = body.progress === true;
  let last = null;
  const doing = (activity) => {
    const line = scrub(activity, body.token);
    if (inLines && line !== last) {
      last = line;
      response.write(`${JSON.stringify({ activity: line })}\n`);
    }
  };
  if (inLines) {
    response.setHeader("content-type", "application/x-ndjson");
  }
  try {
    const askWorker = inLines
      ? (payload, channel = "linear") => needs.ask((line) => response.write(line), payload, channel)
      : null;
    response.end(JSON.stringify(await route(body, doing, askWorker)));
  } catch (error) {
    if (!response.headersSent) {
      response.statusCode = 500;
    }
    response.end(JSON.stringify({ error: String(error instanceof Error ? error.message : error) }));
  }
});

server.listen(PORT, () => {
  // A supervising Node process can wait for the actual listening socket, including an assigned port.
  process.send?.({ type: "listening", port: server.address().port });
});
