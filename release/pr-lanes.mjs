#!/usr/bin/env node
// The lanes a merge runs on main: every workflow whose push trigger matches main and the diff's paths, read from each
// workflow's own `on.push` filter, so the pre-merge list can't miss a lane nobody typed (jai/prhub#168: #173 merged
// after six hand-picked lanes passed, and test-ui-ios, which none of them was, broke main).
//
//   node release/pr-lanes.mjs <base> <head>                     one lane a line: the workflow files a merge runs
//   node release/pr-lanes.mjs <base> <head> --dispatch <ref>    and runs each on <ref> (gh workflow run)
//
// The diff is <base>...<head> (what a squash merge brings), with renames as a delete and an add. The workflows are
// <base>'s and <head>'s together: either may have a lane or a wider filter the other lacks. A filter this script can't
// read fails the run rather than skip a lane. --dispatch runs <head>'s workflow files, so a lane is dispatchable when
// <head>'s has workflow_dispatch; it starts only test-* and lint-* workflows, and none unless every lane can start.
// Pass a freshly fetched base (origin/main) and dispatch on a pushed branch.
import { execFileSync } from "node:child_process";
import { basename } from "node:path";
import { fileURLToPath } from "node:url";

const FILTERS = ["branches", "branches-ignore", "tags", "tags-ignore", "paths", "paths-ignore"];

// A GitHub filter pattern as a regex: `**` crosses `/`, `*` does not. Patterns with ?, +, [ or ] are refused, since a
// wrong reading would drop a lane.
export function globRegex(pattern) {
  if (/[?+[\]]/.test(pattern)) throw new Error(`unsupported filter pattern ${JSON.stringify(pattern)}`);
  let source = "";
  for (let i = 0; i < pattern.length; i += 1) {
    if (pattern.startsWith("**/", i)) { source += "(?:.*/)?"; i += 2; }
    else if (pattern.startsWith("**", i)) { source += ".*"; i += 1; }
    else if (pattern[i] === "*") source += "[^/]*";
    else source += pattern[i].replace(/[.^$|(){}\\]/g, "\\$&");
  }
  return new RegExp(`^${source}$`);
}

// GitHub's rule: the patterns are read in order, `!` excludes again, and the last one that matches wins.
export function matches(patterns, value) {
  let hit = false;
  for (const pattern of patterns) {
    const negated = pattern.startsWith("!");
    if (globRegex(negated ? pattern.slice(1) : pattern).test(value)) hit = !negated;
  }
  return hit;
}

function flowList(text, where) {
  const list = text.trim().match(/^\[(.*)\]$/);
  if (!list) throw new Error(`${where}: expected a [..] list, got ${JSON.stringify(text.trim())}`);
  if (list[1].trim() === "") return [];
  const items = [];
  const item = /\s*(?:"([^"]*)"|'([^']*)'|([^,"'\s][^,"']*?))\s*(,|$)/y;
  for (let found; item.lastIndex < list[1].length;) {
    const at = item.lastIndex;
    found = item.exec(list[1]);
    if (!found) throw new Error(`${where}: can't read the list ${JSON.stringify(text.trim())} at ${at}`);
    items.push(found[1] ?? found[2] ?? found[3]);
    if (found[4] === "") break;
  }
  return items;
}

// The triggers of one workflow file: whether a dispatch can start it, and its push filter (null without one). Reads
// the block form the repo's workflows use; any other shape of `on` or `push` throws.
export function parseTriggers(text, file = "workflow") {
  const lines = text.split("\n");
  const start = lines.findIndex((line) => /^on:\s*(#.*)?$/.test(line));
  if (start < 0) throw new Error(`${file}: no block-form top-level on:`);
  const block = [];
  for (const line of lines.slice(start + 1)) {
    if (line.trim() === "" || /^\s*#/.test(line)) continue;
    if (/^\S/.test(line)) break;
    block.push(line);
  }
  const events = {};
  let event = null;
  for (const line of block) {
    const top = line.match(/^ {2}([\w-]+):\s*(.*)$/);
    if (top) {
      event = top[1];
      events[event] = [];
      if (top[2] !== "" && !top[2].startsWith("#")) {
        throw new Error(`${file}: on.${event} has an inline value this script can't read`);
      }
    } else if (event && /^ {4}/.test(line)) {
      events[event].push(line);
    } else {
      throw new Error(`${file}: unexpected line in on: ${JSON.stringify(line)}`);
    }
  }
  let push = null;
  if (events.push) {
    push = {};
    for (const line of events.push) {
      const filter = line.match(/^ {4}([\w-]+):\s*(.*)$/);
      if (!filter || !FILTERS.includes(filter[1])) {
        throw new Error(`${file}: on.push line this script can't read: ${JSON.stringify(line)}`);
      }
      push[filter[1]] = flowList(filter[2], `${file}: on.push.${filter[1]}`);
    }
  }
  return { dispatch: "workflow_dispatch" in events, push };
}

// Whether a push of these files to `branch` starts this workflow.
export function runsOnPush(push, files, branch = "main") {
  if (!push) return false;
  if (push.branches || push["branches-ignore"]) {
    if (push.branches && !matches(push.branches, branch)) return false;
    if (push["branches-ignore"] && matches(push["branches-ignore"], branch)) return false;
  } else if (push.tags || push["tags-ignore"]) {
    return false; // Tags only: a branch push never starts it.
  }
  if (push.paths) return files.some((file) => matches(push.paths, file));
  if (push["paths-ignore"]) return files.some((file) => !matches(push["paths-ignore"], file));
  return true;
}

// The workflow files ({file: text}) that a push of `files` to main runs, sorted, each with whether it can be dispatched.
export function lanes(workflows, files) {
  return Object.entries(workflows)
    .map(([file, text]) => ({ file, ...parseTriggers(text, file) }))
    .filter(({ push }) => runsOnPush(push, files))
    .map(({ file, dispatch }) => ({ file, dispatch }))
    .sort((a, b) => a.file.localeCompare(b.file));
}

// Starts each lane on `ref`, or none: every lane must be a test-* or lint-* workflow with workflow_dispatch.
export function dispatch(found, ref, run) {
  const refused = found.filter(({ file, dispatch: can }) => !can || !/^(test|lint)-[\w-]+\.ya?ml$/.test(file));
  if (refused.length > 0) {
    throw new Error(`not dispatchable (needs workflow_dispatch, test-* or lint-*): ${refused.map((l) => l.file).join(", ")}`);
  }
  for (const { file } of found) run(["workflow", "run", file, "--ref", ref]);
}

function git(...args) {
  return execFileSync("git", args, { encoding: "utf8", maxBuffer: 64 * 1024 * 1024 });
}

function workflowsAt(rev) {
  return git("ls-tree", "-z", "--name-only", `${rev}:.github/workflows/`).split("\0")
    .filter((name) => /\.ya?ml$/.test(name))
    .map((name) => [name, git("show", `${rev}:.github/workflows/${name}`)]);
}

// The lanes of the diff under <base>'s workflows and <head>'s, together. Dispatchable means <head>'s file can be
// dispatched: a lane only <base> has can't be.
export function readLanes(base, head) {
  const files = git("diff", "--name-only", "--no-renames", "-z", "--end-of-options", `${base}...${head}`)
    .split("\0").filter(Boolean);
  const headFiles = Object.fromEntries(workflowsAt(head));
  const found = new Map();
  for (const workflows of [Object.fromEntries(workflowsAt(base)), headFiles]) {
    for (const { file } of lanes(workflows, files)) {
      found.set(file, { file, dispatch: file in headFiles && parseTriggers(headFiles[file], file).dispatch });
    }
  }
  return [...found.values()].sort((a, b) => a.file.localeCompare(b.file));
}

function main(argv) {
  const usage = "usage: pr-lanes.mjs <base> <head> [--dispatch <ref>]";
  const [base, head, flag, ref, ...rest] = argv;
  if (!base || !head || rest.length > 0 || (flag !== undefined && (flag !== "--dispatch" || !ref))) {
    console.error(usage);
    return 2;
  }
  const found = readLanes(base, head);
  for (const { file } of found) console.log(file);
  if (flag === "--dispatch") {
    dispatch(found, ref, (args) => execFileSync("gh", args, { stdio: "inherit" }));
    console.error(`dispatched ${found.length} lane(s) on ${ref}`);
  }
  return 0;
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  try {
    process.exitCode = main(process.argv.slice(2));
  } catch (error) {
    console.error(`${basename(process.argv[1])}: ${error.message}`);
    process.exitCode = 1;
  }
}
