import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { cpSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";
import { dispatch, lanes, matches, parseTriggers, runsOnPush } from "./pr-lanes.mjs";

// release/pr-lanes.mjs on this repo's own workflows (jai/prhub#168).
const script = fileURLToPath(new URL("pr-lanes.mjs", import.meta.url));
const dir = fileURLToPath(new URL("../.github/workflows/", import.meta.url));
const workflows = Object.fromEntries(readdirSync(dir).filter((name) => /\.ya?ml$/.test(name))
  .map((name) => [name, readFileSync(join(dir, name), "utf8")]));
const names = (files) => lanes(workflows, files).map(({ file }) => file);
// Every workflow a push to main can start, whatever its paths.
const pushLanes = Object.keys(workflows).filter((file) => {
  const { push } = parseTriggers(workflows[file], file);
  return push && runsOnPush({ ...push, paths: undefined, "paths-ignore": undefined }, ["any"]);
}).sort();

// git diff --name-only --no-renames 3baa436b^ 3baa436b: #173, which merged after six hand-picked lanes passed and broke
// test-ui-ios on main.
const pr173 = `PRKit/Sources/PRKit/PRAskSheet.swift PRKit/Sources/PRKit/PRDescriptionView.swift
PRKit/Sources/PRKit/PRKeyLinesSummaryCard.swift PRKit/Sources/PRKit/PRKitHost.swift PRKit/Sources/PRKit/PRScreen.swift
PRKit/Sources/PRKit/PRSession+Diff.swift PRKit/Sources/PRKit/PRSession+ReviewDetails.swift
PRKit/Sources/PRKit/PRSession.swift PRKit/Tests/PRKitTests/Unit/PRReviewDetailsTests.swift
app/PRHub/Views/AccountViews.swift app/PRHubCore/Analytics/AnalyticsEvent.swift app/PRHubCore/App/PRHubHost.swift
app/PRHubCore/Debug/PRHubFixtureEnvironment.swift app/PRHubCore/Hosted/AccountClient.swift
app/PRHubCore/Pairing/DeviceConfig.swift app/PRHubTests/Integration/PRHubTests.swift
app/PRHubTests/Unit/HostedConfigDecodeTests.swift app/PRHubTests/Unit/HostedProtocolTests.swift
app/PRHubUITests/PRHubHostedUITests.swift docs/api.md worker/src/account-core.ts worker/src/account.ts
worker/src/ai-jobs.ts worker/src/ai-problem.ts worker/src/ai-run.ts worker/src/ai.ts worker/src/ask-setup.ts
worker/src/config.ts worker/src/env.ts worker/src/hosted.ts worker/src/index.ts
worker/test/integration/runtime/hosted-ai.test.ts worker/test/integration/runtime/key-lines-status.test.ts
worker/test/unit/hosted.test.ts worker/test/unit/versioned.test.ts`.split(/\s+/);

test("issue 168: #173's diff lists every lane its merge ran on main, test-ui-ios included", () => {
  assert.equal(pr173.length, 35);
  assert.deepEqual(names(pr173), [
    "lint-ios.yml", "lint-prkit.yml", "lint-worker.yml",
    "test-integration-ios.yml", "test-integration-prkit.yml", "test-integration-worker.yml",
    "test-ui-ios.yml", "test-ui-mac.yml", "test-ui-prkit.yml",
    "test-unit-ios.yml", "test-unit-prkit.yml", "test-unit-worker.yml",
  ]);
});

test("issue 168: every lane a push to main runs can be dispatched on a branch", () => {
  assert.equal(pushLanes.length, 13, pushLanes.join(" "));
  const missing = pushLanes.filter((file) => !parseTriggers(workflows[file], file).dispatch);
  assert.deepEqual(missing, [], `no workflow_dispatch: ${missing.join(", ")}`);
  for (const file of pushLanes) assert.match(file, /^(test|lint)-/);
});

test("an app change lists the app's lanes and no Worker or PRKit-only lane", () => {
  assert.deepEqual(names(["app/PRHub/Views/AccountViews.swift"]), [
    "lint-ios.yml", "test-integration-ios.yml", "test-ui-ios.yml", "test-ui-mac.yml", "test-unit-ios.yml",
  ]);
});

test("a release-only diff lists only the lanes whose paths name it", () => {
  assert.deepEqual(names(["release/next-candidate.sh"]), ["lint-workflows.yml"]);
  assert.deepEqual(names(["release/pr-lanes.mjs", "release/pr-lanes.test.mjs"]), ["lint-workflows.yml"]);
  assert.deepEqual(names(["release/app-latest.mjs"]), []);
  assert.deepEqual(names(["docs/workflow.md"]), []);
});

test("a workflow file change lists itself, and lint-workflows", () => {
  for (const file of pushLanes) {
    const found = names([`.github/workflows/${file}`]);
    assert.ok(found.includes(file), `${file}: ${found.join(" ")}`);
    assert.ok(found.includes("lint-workflows.yml"), file);
  }
  assert.deepEqual(names([".github/workflows/release.yml"]), ["lint-workflows.yml"]);
});

test("tag, renovate and dispatch-only workflows never run on a push to main", () => {
  const all = names(Object.keys(workflows).map((file) => `.github/workflows/${file}`).concat(["Package.resolved"]));
  for (const file of ["deploy-worker.yml", "release.yml", "resolve-packages.yml", "generate-release-candidate.yml",
    "notify-update-available.yml", "automerge-renovate.yml"]) assert.ok(!all.includes(file), file);
});

test("GitHub's filter rules: ** crosses folders, * does not, the last match wins", () => {
  assert.ok(matches(["app/**"], "app/a/b/c.swift"));
  assert.ok(!matches(["app/*"], "app/a/b.swift"));
  assert.ok(matches(["**/README.md"], "README.md"));
  assert.ok(!matches(["app/**", "!app/docs/**"], "app/docs/x.md"));
  assert.ok(matches(["app/**", "!app/docs/**", "app/docs/keep.md"], "app/docs/keep.md"));
  const ignored = (files) => lanes({ "x.yml": "on:\n  push:\n    paths-ignore: [\"docs/**\"]\n" }, files).length;
  assert.equal(ignored(["docs/a.md"]), 0);
  assert.equal(ignored(["docs/a.md", "b"]), 1);
  assert.equal(lanes({ "x.yml": "on:\n  push:\n" }, ["anything"]).length, 1);
  assert.equal(lanes({ "x.yml": "on:\n  push:\n    branches-ignore: [main]\n" }, ["a"]).length, 0);
});

test("a filter it can't read fails instead of dropping a lane", () => {
  assert.throws(() => parseTriggers("on: push\n"), /no block-form/);
  assert.throws(() => parseTriggers("on:\n  push:\n    paths:\n      - app/**\n"), /expected a \[..\] list/);
  assert.throws(() => parseTriggers("on:\n  push:\n    types: [x]\n"), /can't read/);
  assert.throws(() => lanes({ "x.yml": "on:\n  push:\n    paths: [\"app/?.swift\"]\n" }, ["a"]), /unsupported/);
  assert.throws(() => parseTriggers("on:\n  push:\n    paths: [\"app/**\" x, b]\n"), /can't read the list/);
  assert.throws(() => parseTriggers("on:\n  push:\n    paths: [a,, b]\n"), /can't read the list/);
});

test("comments and blank lines inside on: don't end it", () => {
  const text = "on:\n# a note at column 0\n\n  push:\n    # paths of the app\n    paths: [\"app/**\", 'x', y]\n  workflow_dispatch:\n";
  assert.deepEqual(parseTriggers(text), { dispatch: true, push: { paths: ["app/**", "x", "y"] } });
});

test("--dispatch starts every lane or none", () => {
  const runs = [];
  dispatch([{ file: "test-ui-ios.yml", dispatch: true }, { file: "lint-ios.yml", dispatch: true }], "ci/x",
    (args) => runs.push(args.join(" ")));
  assert.deepEqual(runs, ["workflow run test-ui-ios.yml --ref ci/x", "workflow run lint-ios.yml --ref ci/x"]);
  const none = [];
  assert.throws(() => dispatch([{ file: "test-a.yml", dispatch: true }, { file: "test-b.yml", dispatch: false }], "r",
    (args) => none.push(args)), /test-b\.yml/);
  assert.throws(() => dispatch([{ file: "release.yml", dispatch: true }], "r", (args) => none.push(args)), /release/);
  assert.deepEqual(none, []);
});

test("the command reads the diff base...head and the head's workflows", (t) => {
  const cwd = mkdtempSync(join(tmpdir(), "pr-lanes-"));
  t.after(() => rmSync(cwd, { recursive: true, force: true }));
  const git = (...args) => execFileSync("git", args, { cwd, encoding: "utf8" }).trim();
  git("init", "--quiet", "--template=");
  git("config", "user.name", "Lanes fixture");
  git("config", "user.email", "fixture@example.com");
  git("config", "commit.gpgSign", "false");
  mkdirSync(join(cwd, ".github"), { recursive: true });
  cpSync(dir, join(cwd, ".github/workflows"), { recursive: true });
  git("add", ".");
  git("commit", "--quiet", "-m", "base");
  const base = git("rev-parse", "HEAD");
  git("mv", ".github/workflows/test-unit-worker.yml", ".github/workflows/test-unit-agent.yml");
  git("rm", "--quiet", ".github/workflows/test-ui-mac.yml");
  mkdirSync(join(cwd, "app"));
  writeFileSync(join(cwd, "app/x.swift"), "");
  git("add", ".");
  git("commit", "--quiet", "-m", "head");
  const run = (...args) => execFileSync("node", [script, ...args], { cwd, encoding: "utf8", stdio: ["ignore", "pipe",
    "pipe"] }).trim().split("\n");
  // test-ui-mac.yml and test-unit-worker.yml are only the base's (the rename's old name matches its own old path): they
  // are listed, and --dispatch refuses before it starts anything.
  const out = run(base, "HEAD");
  assert.deepEqual(out, ["lint-ios.yml", "lint-workflows.yml", "test-integration-ios.yml", "test-ui-ios.yml",
    "test-ui-mac.yml", "test-unit-agent.yml", "test-unit-ios.yml", "test-unit-worker.yml"]);
  assert.throws(() => run(base, "HEAD", "--dispatch", "ci/x"), (error) => /not dispatchable.*test-ui-mac\.yml, test-unit-worker\.yml/
    .test(error.stderr));
});
