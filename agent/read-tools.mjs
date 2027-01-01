// Ask's reads beyond the checkout (docs/api.md, "AI on a subscription"): git in a checkout or a cloned repo, cloning
// another repo, and GETs on GitHub's API. Each is a tool this process runs, never a shell: the agent names a git
// subcommand and its arguments, or an API path, and the token stays here. The vetting below gates each call twice, in
// the PreToolUse hook and again in the tool itself.
import { spawn } from "node:child_process";
import { chmodSync, existsSync, mkdirSync, realpathSync } from "node:fs";
import { basename, dirname, join, resolve } from "node:path";
import { createSdkMcpServer, tool } from "@anthropic-ai/claude-agent-sdk";
import {
  cantAccess,
  checkReadOnlyHooks as checkGate,
  cloneRefusal,
  gitRefusal,
  isInside as isInsideBy,
  readOnlyHooks as gate,
  SERVER,
} from "./gate.mjs";
import {
  actHandler,
  draftReviewHandler,
  githubApiHandler,
  LINEAR_ACTS,
  linearActHandler,
  linearReadHandler,
  reply,
} from "./replies.mjs";
import {
  checkoutTargets,
  DRAFT_COMMENTS,
  GIT_READS,
  gitArgv,
  gitCommand,
  gitEnv,
  INPUTS,
} from "./vet.mjs";

export { CHECK_TOOLS, checkToolNames, readToolNames, SERVER, WEB_TOOLS } from "./gate.mjs";
export { ACTS, LINEAR_ACTS } from "./replies.mjs";

/**
 * The real directory for a git call: `dir` with symlinks followed, inside `scope`, and each argument that names an
 * existing file resolving inside it. A repo's committed symlink can't point git elsewhere.
 */
export function realGitDir(dir, scope, args) {
  const real = realOf(dir);
  if (!isInside(scope, real)) {
    return { refused: "That repo is outside this person's files." };
  }
  for (const arg of args.slice(1)) {
    const candidate = resolve(real, arg);
    if (!arg.startsWith("-") && existsSync(candidate) && !isInside(real, candidate)) {
      return { refused: `${arg} is a link out of the repo.` };
    }
  }
  return { dir: real };
}

/** Whether `path`, symlinks followed on disk, is inside `root`. A path that does not exist yet is judged as written. */
export function isInside(root, path) {
  return isInsideBy(root, path, realOf);
}

/** `path` with symlinks followed as far as it exists; the rest as written. */
function realOf(path) {
  try {
    return realpathSync(path);
  } catch {
    const parent = dirname(path);
    return parent === path ? path : join(realOf(parent), basename(path));
  }
}

/** The PreToolUse gate (`gate.mjs`), with symlinks followed on disk. */
export function readOnlyHooks(cwd, clones, reachable = null, realpath = realOf, options = {}) {
  return gate(cwd, clones, reachable, realpath, options);
}

/** Strictly read-only PreToolUse gate for `/check`, with symlinks followed on disk. */
export function checkReadOnlyHooks(cwd, clones, reachable = null, realpath = realOf) {
  return checkGate(cwd, clones, reachable, realpath);
}

/** A repo's config, read only once git has set it up: a defence beside `SAFE_GIT` (vet.mjs), as no read tool writes it. */
export function lockConfig(dir) {
  try {
    chmodSync(`${dir}/.git/config`, 0o444);
  } catch {}
}

/** Most bytes of output kept from one git command: the rest is dropped and the command stopped. */
const GIT_OUTPUT_MAX = 8 * 1024 * 1024;

/**
 * Git in `dir` with an empty stdin, so a command that reads it (`cat-file --batch`, `shortlog` with no revision) ends
 * at once. Git's own words on a failure, never the command line: that carries the token's header.
 */
export function runGit(dir, args, token, timeout = 120_000) {
  return new Promise((done) => {
    const child = spawn("git", gitArgv(dir, args, token), {
      env: gitEnv(),
      stdio: ["ignore", "pipe", "pipe"],
      timeout,
    });
    const out = [];
    const err = [];
    let size = 0;
    child.stdout.on("data", (chunk) => {
      size += chunk.length;
      if (size <= GIT_OUTPUT_MAX) {
        out.push(chunk);
      } else {
        child.kill();
      }
    });
    child.stderr.on("data", (chunk) => err.push(chunk));
    child.on("error", (error) => done({ ok: false, text: `git could not run: ${error.message}` }));
    child.on("close", (code, signal) => {
      const stdout = Buffer.concat(out).toString();
      if (code === 0 || (size > GIT_OUTPUT_MAX && stdout)) {
        done({ ok: true, text: stdout });
        return;
      }
      done({
        ok: false,
        text: Buffer.concat(err).toString().trim() || `git exited ${code ?? signal ?? "?"}`,
      });
    });
  });
}

/**
 * The tools, for one question. `prDir` is the PR's checkout of `prRepo`; `clones` is where this person's other repos
 * go; `scope` holds both, and git never runs outside it. `token`, read only, reaches GitHub; null leaves git on the
 * checkout alone. `reachable`, hosted, names the repos the token reaches: no other clone is read or made.
 */
export function readTools({
  prDir,
  prRepo,
  clones,
  scope,
  token,
  locked,
  reachable = null,
  onDraft = () => {},
  onAct = () => {},
  onLinear = () => {},
  askWorker = null,
  askGitHub = null,
  mode = "ask",
  autoApprove = false,
  includeDraftReview = !autoApprove,
}) {
  const isCheck = mode === "check";
  const interactiveTools = isCheck
    ? []
    : [
        ...(includeDraftReview ? [draftReviewTool(onDraft)] : []),
        actTool(onAct, askGitHub, autoApprove),
        linearActTool(onLinear, askWorker, autoApprove),
        // Linear tools exist only when the Worker answers them: it holds the key, this process never does.
        ...(askWorker ? linearReadTools(askWorker) : []),
      ];
  const dirOf = (repo) => (repo === undefined ? prDir : `${clones}/${repo}`);
  const git = tool(
    "git",
    `Runs one read-only git command, without a shell: ${[...GIT_READS.keys()].join(", ")}, each with a fixed set of options; a refused option says which ones it takes. \`repo\` (owner/name) picks a repo you cloned with clone_repo; leave it out for the PR's checkout of ${prRepo}.`,
    INPUTS.git,
    async ({ args, repo }) => {
      const refused = gitRefusal(args, repo, reachable);
      if (refused) {
        return reply(refused, token, true);
      }
      if (!existsSync(`${dirOf(repo)}/.git`)) {
        return reply(`${repo} is not cloned yet: clone it with clone_repo first.`, token, true);
      }
      const real = realGitDir(dirOf(repo), scope, args);
      if (real.refused) {
        return reply(real.refused, token, true);
      }
      const { ok, text } = await runGit(real.dir, gitCommand(args), token);
      return reply(text || "(no output)", token, !ok);
    },
  );
  const githubApi =
    token || askGitHub
      ? tool(
          "github_api",
          isCheck
            ? "Calls GitHub's REST API (GET only on any /... path of api.github.com) to inspect PR reviews, review comments (/repos/<owner>/<repo>/pulls/<n>/comments), issue comments, files, commits, compare diffs, or file contents."
            : "Calls GitHub's REST or GraphQL API (GET, POST, PUT, PATCH, DELETE on any /... path of api.github.com, including /graphql) with the reviewer's permissions. Use GET for org repos (/orgs/<org>/repos), code search (/search/code?q=...), file contents (/repos/<owner>/<repo>/contents/...), PRs, reviews, comments, issues, releases, tags, commits, compare, check runs, and workflow runs. Use POST, PUT, PATCH, or DELETE whenever the reviewer instructs you to perform any GitHub write not covered by github_act (such as editing title/assignees/reviewers, dismissing a review, closing/reopening a PR, re-running a workflow, or acting on another repo or issue).",
          INPUTS.github_api,
          githubApiHandler({ token, prRepo, askGitHub, readOnlyOnly: isCheck }),
        )
      : null;
  if (!token) {
    return createSdkMcpServer({
      name: SERVER,
      tools: [git, ...(githubApi ? [githubApi] : []), ...interactiveTools],
      alwaysLoad: true,
    });
  }
  const cloneRepo = tool(
    "clone_repo",
    "Clones a GitHub repo, read only, at its default branch or `ref` (a branch, tag or commit), with its branches and tags. Use it to inspect another service, caller, env var or Terraform/infra config, shared workflow, or library repo before calling anything unknown. Read it with Read, Grep and Glob at the directory it names, or with git and `repo`. Cloning again updates it.",
    INPUTS.clone_repo,
    async ({ repo, ref }) => {
      const refused = cloneRefusal(repo, ref, reachable);
      if (refused) {
        return reply(refused, token, true);
      }
      const dir = dirOf(repo);
      return locked(dir, async () => {
        if (!existsSync(`${dir}/.git`)) {
          mkdirSync(dir, { recursive: true });
          const made = await runGit(dir, ["init", "-q"], null);
          if (!made.ok) {
            return reply(made.text, token, true);
          }
          await runGit(dir, ["remote", "add", "origin", `https://github.com/${repo}.git`], null);
        }
        const specs = [
          "+HEAD:refs/remotes/origin/HEAD",
          "+refs/heads/*:refs/remotes/origin/*",
          "+refs/tags/*:refs/tags/*",
        ];
        const fetched = await runGit(
          dir,
          ["fetch", "-q", "--filter=blob:none", "origin", ...specs],
          token,
          300_000,
        );
        if (!fetched.ok) {
          return reply(
            `Could not clone ${repo}: ${fetched.text}\n${cantAccess(repo)}`,
            token,
            true,
          );
        }
        const { fetch: commit, targets } = checkoutTargets(ref);
        if (commit) {
          await runGit(
            dir,
            ["fetch", "-q", "--filter=blob:none", "origin", commit],
            token,
            300_000,
          );
        }
        for (const target of targets) {
          const moved = await runGit(
            dir,
            ["checkout", "-q", "--force", "--detach", target],
            token,
            300_000,
          );
          if (moved.ok) {
            lockConfig(dir);
            const head = await runGit(dir, ["rev-parse", "HEAD"], null);
            return reply(
              `${repo} is at ${head.text.trim()} (${ref ?? "default branch"}), in ${dir}.`,
              token,
            );
          }
        }
        return reply(`${repo} has no branch, tag or commit ${ref}.`, token, true);
      });
    },
  );
  return createSdkMcpServer({
    name: SERVER,
    tools: [git, cloneRepo, githubApi, ...interactiveTools],
    alwaysLoad: true,
  });
}

/**
 * A review drafted as a card without posting: only for explicit draft requests or proactive unrequested suggestions.
 */
function draftReviewTool(onDraft) {
  return tool(
    "draft_review",
    `Drafts a review card for this PR without posting: a verdict, summary, and up to ${DRAFT_COMMENTS} diff-line comments. Use ONLY when the reviewer explicitly asks to draft a review to edit/confirm first or when you proactively suggest an unrequested review. Never call draft_review when the reviewer asks you to submit a review, approve, or request changes—call github_act instead. Never offer in prose to draft it later, and never say a draft is posted. Each comment must be on a line the PR's diff shows (side RIGHT for new lines, LEFT for removed lines).`,
    INPUTS.draft_review,
    draftReviewHandler(onDraft),
  );
}

/**
 * Acting on the PR as the reviewer, with their own GitHub permissions: executes immediately via the Worker when
 * `askGitHub` is available (returning the live GitHub result/URL), or queues for post-turn execution otherwise.
 */
function actTool(onAct, askGitHub, autoApprove = false) {
  const autoNote = autoApprove
    ? " Auto-approve is ON: execute GitHub actions directly without confirmation cards and report what you executed with live URLs."
    : "";
  return tool(
    "github_act",
    `Executes a PR action on GitHub immediately as the reviewer, with their own permissions, and returns the live result (and GitHub URL when created).${autoNote} Call this whenever the reviewer's message asks to request changes, approve, post a review, comment, reply, resolve, label, merge, update branch, edit the PR, or manage pending review drafts (never bounce back a draft_review card instead). One action per call:
- {"kind":"review","event":"APPROVE"|"REQUEST_CHANGES"|"COMMENT","body":"…","commit":"<head sha>","comments":[{"path":"…","line":12,"side":"RIGHT","body":"…"}]} (if the reviewer already has pending draft comments on GitHub, they are automatically included and submitted with the review)
- {"kind":"pending_submit","event":"APPROVE"|"REQUEST_CHANGES"|"COMMENT","body":"…"}: submit existing pending draft comments
- {"kind":"pending_add","pullRequest":"<node id>","path":"…","line":12,"side":"RIGHT"|"LEFT","body":"…"} or {"kind":"pending_reply"|"pending_edit"|"pending_delete"|"pending_discard", ...}
- {"kind":"comment","body":"…"}: comment on the PR
- {"kind":"line","body":"…","commit":"<head sha>","path":"…","line":12,"side":"RIGHT"|"LEFT"}: one standalone inline comment, which notifies the author at once. Use it only for a single comment with no review. Several inline comments, or comments that go with a review, go in one review's "comments" (or pending_add each, then pending_submit), so the author gets one notification; a submitted review takes no more comments
- {"kind":"reply","thread":"<thread node id>","body":"…"}: reply to a review thread
- {"kind":"resolve","thread":"<thread node id>","resolved":true|false}: resolve or unresolve a review thread
- {"kind":"label_add","name":"…"} / {"kind":"label_remove","name":"…"}: add or remove a label on the PR
- {"kind":"merge","method":"merge"|"squash"|"rebase","commit":"<head sha>"}: merge the PR
- {"kind":"update_branch","commit":"<head sha>"}: update the PR branch
- {"kind":"edit_body","body":"…"} / {"kind":"checkbox","index":0,"checked":true} / {"kind":"remove_request"} / {"kind":"viewed","pullRequest":"<node id>","path":"…","viewed":true}
A line comment must be on a line the diff shows. For any other GitHub write (other repos, editing title/assignees/reviewers, dismissing reviews, GraphQL, etc.), use github_api.`,
    INPUTS.github_act,
    actHandler(onAct, askGitHub),
  );
}

/** Linear tools executed in the Worker with the reviewer's own Linear API key (which never enters this container). */
function linearReadTools(askWorker) {
  return [
    tool(
      "linear_issue",
      "Reads one Linear ticket by its key, such as ENG-12: title, description, state, owner (assignee), the agent it is delegated to, labels, parent, sub-issues and linked pull requests. With `comments` true, its newest comments too. The PR's own tickets are already in your instructions: use this for their comments, or for another ticket.",
      INPUTS.linear_issue,
      linearReadHandler(askWorker, "issue"),
    ),
    tool(
      "linear_search",
      "Finds Linear tickets by a key or by words: up to 10, each with its key, title, state and owner. Read one in full with linear_issue.",
      INPUTS.linear_search,
      linearReadHandler(askWorker, "search"),
    ),
    tool(
      "linear_api",
      "Runs any Linear GraphQL query or mutation using the reviewer's Linear API key. Use whenever the reviewer instructs you to update a ticket (state, assignee, delegate, priority, labels, description, title), create an issue, or run any Linear read/write beyond linear_issue, linear_search, and linear_act.",
      INPUTS.linear_api,
      linearReadHandler(askWorker, "graphql"),
    ),
  ];
}

/**
 * Comments on Linear tickets as the reviewer: with `post: true` posts immediately via the Worker; otherwise proposes
 * a 1-tap confirmation card for the phone.
 */
function linearActTool(onLinear, askWorker, autoApprove = false) {
  const description = autoApprove
    ? `Comments on a Linear ticket as the reviewer, resolving @Name mentions automatically. Auto-approve is ON: \`post\` defaults to \`true\`, so comments post immediately in this turn and return the live Linear comment URL (and any started agent session) with no confirmation card. Only pass \`post: false\` if the reviewer explicitly asks for a draft card to confirm first. Write each mention as a single @Name token with no spaces (use the exact delegate name, or join multi-word names like @AlexDoe).`
    : `Comments on a Linear ticket as the reviewer, resolving @Name mentions automatically. Set \`post: true\` to post immediately in this turn and return the live Linear comment URL whenever the reviewer explicitly instructs you to comment or tag someone on a ticket ("comment on ENG-12", "tag Octbot on the ticket"). Leave \`post\` false/omitted ONLY when the reviewer asks for a draft to confirm first OR when you proactively propose a 1-tap card after checking relevant accessible repos and a real non-code unknown remains that only the ticket's delegated agent or assignee can answer — never ask permission in prose, and propose the card tagging @<delegate> (or @<assignee> when there is no delegate) with the exact question instead of telling the reviewer to ask them. Write each mention as a single @Name token with no spaces (use the exact delegate name, or join multi-word names like @AlexDoe). Up to ${LINEAR_ACTS} proposed cards a turn.`;
  return tool(
    "linear_act",
    description,
    INPUTS.linear_act,
    linearActHandler(onLinear, askWorker, autoApprove),
  );
}
