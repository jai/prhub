import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

// release/next-candidate.sh with generate-release-candidate.yml's component tags and paths, on a fixture repo. Needs
// git-cliff on PATH (lint-workflows.yml runs it under `npx --package git-cliff@2.14.2`).
const script = fileURLToPath(new URL("next-candidate.sh", import.meta.url));
const workflow = readFileSync(new URL("../.github/workflows/generate-release-candidate.yml", import.meta.url), "utf8");
const components = Object.fromEntries(
  [...workflow.matchAll(/- component: (\w+)\n\s+tag: (\S+)\n\s+paths: (.+)\n/g)]
    .map(([, component, tag, paths]) => [component, [tag, ...paths.trim().split(/\s+/)]]),
);
assert.deepEqual(Object.keys(components).sort(), ["ios", "prkit", "worker"]);

function fixture(t) {
  const cwd = mkdtempSync(join(tmpdir(), "next-candidate-"));
  t.after(() => rmSync(cwd, { recursive: true, force: true }));
  const git = (...args) => execFileSync("git", args, { cwd, encoding: "utf8" }).trim();
  git("init", "--quiet", "--template=");
  git("config", "user.name", "Release fixture");
  git("config", "user.email", "fixture@example.com");
  git("config", "commit.gpgSign", "false");
  git("config", "tag.gpgSign", "false");
  const commit = (message, files) => {
    for (const [path, contents] of Object.entries(files)) {
      mkdirSync(join(cwd, path, ".."), { recursive: true });
      writeFileSync(join(cwd, path), contents);
    }
    git("add", ".");
    git("commit", "--quiet", "-m", message);
    return git("rev-parse", "--short", "HEAD");
  };
  const candidate = (component) => execFileSync("bash", [script, component, ...components[component]], {
    cwd, encoding: "utf8", env: { ...process.env, GIT_CLIFF: "git-cliff" }, stdio: ["ignore", "pipe", "inherit"],
  }).trim();
  commit("fix: last release", {
    "app/Account.swift": "account v1\n",
    "PRKit/Ask.swift": "ask v1\n",
    "worker/ask.ts": "ask v1\n",
    "Package.resolved": "feedbackkit 0.51.0\n",
  });
  for (const tag of ["ios-v0.59.4", "v0.59.4", "worker-v0.53.0"]) git("tag", tag);
  return { git, commit, candidate };
}

const change = { "app/Account.swift": "account v2\n", "PRKit/Ask.swift": "ask v2\n", "worker/ask.ts": "ask v2\n" };

test("jai/prhub#174: a change and its revert since the last release cut nothing", (t) => {
  // The 14 Dec sequence: #173, then its revert, with no release between.
  const repo = fixture(t);
  repo.commit("fix(ai): explain missing AI summaries (#173)", change);
  repo.git("revert", "--no-edit", "HEAD");
  for (const component of ["ios", "prkit", "worker"]) assert.equal(repo.candidate(component), "", component);
});

test("jai/prhub#174: a ci: commit on a shared path after a change and its revert cuts nothing", (t) => {
  const repo = fixture(t);
  repo.commit("fix(ai): explain missing AI summaries (#173)", change);
  repo.git("revert", "--no-edit", "HEAD");
  repo.commit("ci(release): cut no candidate while a component matches its last release", { Makefile: "lint:\n" });
  for (const component of ["ios", "prkit", "worker"]) assert.equal(repo.candidate(component), "", component);
});

test("jai/prhub#174: reverting the revert brings the change back", (t) => {
  const repo = fixture(t);
  repo.commit("fix(ai): explain missing AI summaries (#173)", change);
  repo.git("revert", "--no-edit", "HEAD");
  repo.git("revert", "--no-edit", "HEAD");
  const head = repo.git("rev-parse", "--short", "HEAD");
  assert.equal(repo.candidate("ios"), `rc-ios-v0.59.5-${head}`);
  assert.equal(repo.candidate("worker"), `rc-worker-v0.53.1-${head}`);
});

test("jai/prhub#174: a revert cancels only the commit it names as reverted", (t) => {
  const repo = fixture(t);
  repo.commit("fix(ai): explain missing AI summaries (#173)", { "app/Account.swift": "account v2\n" });
  const reverted = repo.git("rev-parse", "HEAD");
  const kept = repo.commit("fix(mac): keep the list beside details", { "app/List.swift": "list v2\n" });
  repo.git("revert", "--no-commit", reverted);
  repo.git("commit", "--quiet", "-m", `Revert #173\n\nThis reverts commit ${reverted}. ${kept} stays.`);
  const head = repo.git("rev-parse", "--short", "HEAD");
  assert.equal(repo.candidate("ios"), `rc-ios-v0.59.5-${head}`);
});

test("jai/prhub#174: a real change still cuts every component it touches", (t) => {
  const repo = fixture(t);
  const head = repo.commit("fix(ai): explain missing AI summaries (#173)", change);
  assert.equal(repo.candidate("ios"), `rc-ios-v0.59.5-${head}`);
  assert.equal(repo.candidate("prkit"), `rc-prkit-v0.59.5-${head}`);
  assert.equal(repo.candidate("worker"), `rc-worker-v0.53.1-${head}`);
});

test("jai/prhub#174: the reland after a revert cuts fresh candidates past a leftover RC tag", (t) => {
  const repo = fixture(t);
  repo.commit("fix(ai): explain missing AI summaries (#173)", change);
  repo.git("revert", "--no-edit", "HEAD");
  const reverted = repo.git("rev-parse", "--short", "HEAD");
  // What the 12:00 UTC run left behind: an unreleased iOS RC and a released no-op Worker, both on the revert.
  for (const tag of [`rc-ios-v0.59.5-${reverted}`, `rc-worker-v0.53.1-${reverted}`, "worker-v0.53.1"]) {
    repo.git("tag", tag);
  }
  const head = repo.commit("fix(ai): explain missing AI summaries (#168)", change);
  assert.equal(repo.candidate("ios"), `rc-ios-v0.59.5-${head}`);
  assert.equal(repo.candidate("prkit"), `rc-prkit-v0.59.5-${head}`);
  assert.equal(repo.candidate("worker"), `rc-worker-v0.53.2-${head}`);
});

test("a FeedbackKit-only lockfile update still cuts iOS and PRKit, not the Worker", (t) => {
  const repo = fixture(t);
  const head = repo.commit("chore(deps): update dependency jai/feedbackkit to v0.52.0", {
    "Package.resolved": "feedbackkit 0.52.0\n",
  });
  assert.equal(repo.candidate("ios"), `rc-ios-v0.59.5-${head}`);
  assert.equal(repo.candidate("prkit"), `rc-prkit-v0.59.5-${head}`);
  assert.equal(repo.candidate("worker"), "");
});

test("an RC tag already on the head is not cut again", (t) => {
  const repo = fixture(t);
  const head = repo.commit("fix(ai): explain missing AI summaries (#173)", change);
  repo.git("tag", `rc-ios-v0.59.5-${head}`);
  assert.equal(repo.candidate("ios"), "");
  assert.equal(repo.candidate("prkit"), `rc-prkit-v0.59.5-${head}`);
});
