import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { INTERVAL, PATIENCE, REPUSHES, confirm, repushTag, runFor } from "./confirm-xcode-cloud-run.mjs";

const TAG = "ios-v0.39.0";
const LOOKS = PATIENCE / INTERVAL + 1;

/** App Store Connect's build runs document: each run is [number, the name of its tag or branch, "TAG" or "BRANCH"]. */
function buildRuns(...runs) {
  return {
    data: runs.map(([number, name, kind = "TAG"]) => ({
      id: `run${number}`,
      attributes: { number, createdDate: `2026-11-25T0${number % 10}:00:00Z` },
      relationships: { sourceBranchOrTag: { data: { type: "scmGitReferences", id: `${kind}-${name}` } } },
    })),
    included: runs.map(([, name, kind = "TAG"]) => ({
      type: "scmGitReferences", id: `${kind}-${name}`, attributes: { name, kind },
    })),
  };
}

/**
 * A stubbed App Store Connect and a stubbed push. `answers` are what Xcode Cloud's runs are at each look, in order; the
 * last one stays. An answer that is an Error is a look that fails.
 */
function stub(answers) {
  const calls = { looks: 0, pushes: 0, slept: 0, log: [] };
  const request = async (method, path) => {
    if (path.startsWith("apps/")) return { data: { id: "product1" } };
    const answer = answers[Math.min(calls.looks, answers.length - 1)];
    calls.looks += 1;
    if (answer instanceof Error) throw answer;
    return answer;
  };
  return {
    calls,
    options: {
      tag: TAG,
      find: () => runFor(request, TAG),
      repush: async () => {
        calls.pushes += 1;
      },
      sleep: async (seconds) => {
        calls.slept += seconds;
      },
      log: (line) => calls.log.push(line),
    },
  };
}

test("Xcode Cloud's run for a tag is found by the tag's name, among other tags and a branch of that name", async () => {
  const paths = [];
  const request = async (method, path) => {
    paths.push(`${method} ${path}`);
    return path.startsWith("apps/")
      ? { data: { id: "product1" } }
      : buildRuns([314, "ios-v0.40.0"], [313, TAG, "BRANCH"], [312, TAG], [311, "ios-v0.38.0"]);
  };
  assert.deepEqual(await runFor(request, TAG), { number: 312, created: "2026-11-25T02:00:00Z" });
  assert.equal(await runFor(request, "ios-v0.37.0"), undefined);
  assert.equal(paths[0], "GET apps/6831601628/ciProduct?fields[ciProducts]=name");
  assert.match(paths[1], /^GET ciProducts\/product1\/buildRuns\?sort=-number&limit=25&include=sourceBranchOrTag&/);
});

const COMMIT = "83550a4c0ffee0000000000000000000000000aa";
/** The build runs query main had before jai/prhub#187, which found 0.59.7's run: it stays byte for byte the same. */
const RUNS_QUERY = "GET ciProducts/product1/buildRuns?sort=-number&limit=25&include=sourceBranchOrTag&" +
  "fields[ciBuildRuns]=number,createdDate,sourceBranchOrTag&fields[scmGitReferences]=name,kind";

/**
 * A build runs document as App Store Connect gave it after the tag was deleted and pushed again (jai/prhub#187): run
 * 316's git reference comes without attributes.
 */
function afterRepush() {
  const runs = buildRuns([315, "ios-v0.38.0"], [314, TAG, "BRANCH"]);
  runs.data.unshift({
    id: "run316",
    attributes: { number: 316, createdDate: "2026-12-23T01:29:00Z" },
    relationships: { sourceBranchOrTag: { data: { type: "scmGitReferences", id: "deleted-ref" } } },
  });
  runs.included.unshift({ type: "scmGitReferences", id: "deleted-ref" });
  return runs;
}

/**
 * `request` for runFor that answers `runs` for the build runs and, for one run, the commit in `commits` under its id
 * (an Error is a request that fails). `paths` gets every request.
 */
function answering(runs, commits = {}) {
  const paths = [];
  const request = async (method, path) => {
    paths.push(`${method} ${path}`);
    if (path.startsWith("apps/")) return { data: { id: "product1" } };
    const one = path.match(/^ciBuildRuns\/([^?]+)\?fields\[ciBuildRuns\]=sourceCommit$/);
    if (!one) return runs;
    const commit = commits[one[1]];
    if (commit instanceof Error) throw commit;
    return { data: { id: one[1], attributes: commit ? { sourceCommit: { commitSha: commit } } : {} } };
  };
  return { paths, request };
}

test("#187 the build runs query is the one main had, and runs with named git references need no other request", async () => {
  const { paths, request } = answering(buildRuns([314, "ios-v0.40.0"], [313, TAG]));
  assert.equal((await runFor(request, TAG, { commit: COMMIT })).number, 313);
  assert.deepEqual(paths.slice(1), [RUNS_QUERY]);
});

test("#187 a git reference without attributes does not hide the run for the right tag", async () => {
  const runs = afterRepush();
  runs.data.push(...buildRuns([313, TAG]).data);
  runs.included.push(...buildRuns([313, TAG]).included);
  const { paths, request } = answering(runs);
  assert.deepEqual(await runFor(request, TAG, { commit: COMMIT }), { number: 313, created: "2026-11-25T03:00:00Z" });
  assert.deepEqual(paths.slice(1), [RUNS_QUERY]);
});

test("#187 a stale git reference without attributes is not the tag's run: the answer is no run, not a failure", async () => {
  const { paths, request } = answering(afterRepush(), { run316: "another0commit" });
  assert.equal(await runFor(request, TAG, { commit: COMMIT }), undefined);
  assert.deepEqual(paths.slice(1), [RUNS_QUERY, "GET ciBuildRuns/run316?fields[ciBuildRuns]=sourceCommit"]);
});

test("#187 a run whose git reference has no attributes is the tag's run when its own request names the tag's commit", async () => {
  const { paths, request } = answering(afterRepush(), { run316: COMMIT });
  assert.deepEqual(await runFor(request, TAG, { commit: COMMIT }), { number: 316, created: "2026-12-23T01:29:00Z" });
  assert.deepEqual(paths.slice(1), [RUNS_QUERY, "GET ciBuildRuns/run316?fields[ciBuildRuns]=sourceCommit"]);
  // Without the tag's commit there is no telling: that is not "no run".
  await assert.rejects(runFor(answering(afterRepush(), { run316: COMMIT }).request, TAG), /run #316 has no tag or branch name/);
});

test("#187 the run's own request fails or names no commit: the look fails, not 'no run'", async () => {
  const failing = answering(afterRepush(), { run316: new Error("GET ciBuildRuns/run316: HTTP 500") });
  await assert.rejects(runFor(failing.request, TAG, { commit: COMMIT }), /HTTP 500/);
  await assert.rejects(runFor(answering(afterRepush()).request, TAG, { commit: COMMIT }), /run #316 has no tag or branch name and no commit/);
});

test("#187 the tag is not pushed again while a run has neither a name nor a commit", async () => {
  const none = buildRuns([312, "ios-v0.38.0"]);
  const { calls, options } = stub([...Array(LOOKS).fill(none), afterRepush()]);
  await assert.rejects(confirm(options), (error) => {
    assert.match(error.message, /could not tell whether Xcode Cloud has a run for ios-v0\.39\.0, so nothing was pushed again/);
    assert.match(error.message, /run #316 has no tag or branch name and no commit/);
    return true;
  });
  assert.deepEqual([calls.pushes, calls.looks], [1, 2 * LOOKS]);
});

test("#187 more than one run for the tag: the newest is the answer and the others are named", async () => {
  const runs = buildRuns([316, TAG], [315, "ios-v0.38.0"], [313, TAG]);
  assert.deepEqual(await runFor(answering(runs).request, TAG), { number: 316, created: "2026-11-25T06:00:00Z", others: [313] });
  const { calls, options } = stub([runs]);
  assert.equal((await confirm(options)).number, 316);
  assert.match(calls.log.at(-1), /Xcode Cloud also has run #313 for ios-v0\.39\.0/);
});

test("a run that is there at once: nothing is pushed again and nothing waits", async () => {
  const { calls, options } = stub([buildRuns([313, TAG])]);
  assert.equal((await confirm(options)).number, 313);
  assert.deepEqual([calls.looks, calls.pushes, calls.slept], [1, 0, 0]);
});

test("a run that starts a little late is waited for, not pushed for", async () => {
  const none = buildRuns([312, "ios-v0.38.0"]);
  const { calls, options } = stub([none, none, buildRuns([313, TAG])]);
  assert.equal((await confirm(options)).number, 313);
  assert.deepEqual([calls.looks, calls.pushes, calls.slept], [3, 0, 2 * INTERVAL]);
});

test("no run after the wait: the tag is pushed again, and the run that push starts is the answer", async () => {
  const none = buildRuns([312, "ios-v0.38.0"]);
  const { calls, options } = stub([...Array(LOOKS).fill(none), buildRuns([313, TAG])]);
  assert.equal((await confirm(options)).number, 313);
  assert.deepEqual([calls.looks, calls.pushes, calls.slept], [LOOKS + 1, 1, PATIENCE]);
  assert.match(calls.log[0], /No Xcode Cloud run for ios-v0\.39\.0 after 180 s\. Pushing the tag again \(1 of 2\)/);
});

test("a run that never starts: the tag is pushed again twice and no more, then it fails and says what to do", async () => {
  const { calls, options } = stub([buildRuns([312, "ios-v0.38.0"])]);
  await assert.rejects(confirm(options), (error) => {
    assert.match(error.message, /started no run for ios-v0\.39\.0: the tag was pushed 3 times/);
    assert.match(error.message, /What to do: .*Xcode Cloud.*re-run this job/);
    return true;
  });
  assert.equal(calls.pushes, REPUSHES);
  assert.equal(calls.looks, (REPUSHES + 1) * LOOKS);
  assert.equal(calls.slept, (REPUSHES + 1) * PATIENCE);
});

test("a look that fails is tried again", async () => {
  const { calls, options } = stub([new Error("HTTP 503"), buildRuns([313, TAG])]);
  assert.equal((await confirm(options)).number, 313);
  assert.deepEqual([calls.looks, calls.pushes], [2, 0]);
});

test("App Store Connect not answering is not 'no run': nothing is pushed again", async () => {
  const { calls, options } = stub([new Error("HTTP 503")]);
  await assert.rejects(confirm(options), /could not tell whether Xcode Cloud has a run for ios-v0\.39\.0, so nothing was pushed again: HTTP 503/);
  assert.deepEqual([calls.looks, calls.pushes], [LOOKS, 0]);
});

test("a dry run looks once, waits for nothing and pushes nothing", async () => {
  const missing = stub([buildRuns([312, "ios-v0.38.0"])]);
  await assert.rejects(confirm({ ...missing.options, dryRun: true }), /has no run for ios-v0\.39\.0\. Dry run: nothing was pushed/);
  assert.deepEqual([missing.calls.looks, missing.calls.pushes, missing.calls.slept], [1, 0, 0]);

  const found = stub([buildRuns([313, TAG])]);
  assert.equal((await confirm({ ...found.options, dryRun: true })).number, 313);
  assert.deepEqual([found.calls.looks, found.calls.pushes, found.calls.slept], [1, 0, 0]);
});

/** A throwaway origin and a checkout of it with an annotated tag pushed, as the release job has them. */
function repositories(t) {
  const root = mkdtempSync(join(tmpdir(), "confirm-xcode-cloud-run-"));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const git = (cwd, ...args) =>
    execFileSync("git", ["-c", "user.name=test", "-c", "user.email=test@example.com", "-c", "tag.gpgsign=false", ...args], {
      cwd, encoding: "utf8", stdio: ["ignore", "pipe", "pipe"],
    }).trim();
  const origin = join(root, "origin.git");
  const checkout = join(root, "checkout");
  git(root, "init", "--quiet", "--bare", origin);
  git(root, "init", "--quiet", checkout);
  git(checkout, "remote", "add", "origin", origin);
  git(checkout, "commit", "--quiet", "--allow-empty", "-m", "a release");
  git(checkout, "tag", "-a", TAG, "-m", "notes");
  git(checkout, "push", "--quiet", "origin", `refs/tags/${TAG}`);
  return { git, origin, checkout };
}

test("pushing again deletes origin's tag and pushes the same tag object", (t) => {
  const { git, origin, checkout } = repositories(t);
  const object = git(origin, "rev-parse", `refs/tags/${TAG}`);
  // What origin receives, one line for each change to a ref, as GitHub turns each into an event: "<old> <new> <ref>".
  const received = join(origin, "received");
  writeFileSync(join(origin, "hooks", "post-receive"), `#!/bin/sh\ncat >> "${received}"\n`, { mode: 0o755 });
  repushTag(TAG, { cwd: checkout });
  const none = "0".repeat(object.length);
  assert.deepEqual(readFileSync(received, "utf8").trim().split("\n"), [
    `${object} ${none} refs/tags/${TAG}`,
    `${none} ${object} refs/tags/${TAG}`,
  ]);
  assert.equal(git(origin, "rev-parse", `refs/tags/${TAG}`), object);
});

test("a tag that someone moved on origin is left alone", (t) => {
  const { git, origin, checkout } = repositories(t);
  git(origin, "tag", "-f", "-a", TAG, "-m", "moved by someone else", `${TAG}^{commit}`);
  const moved = git(origin, "rev-parse", `refs/tags/${TAG}`);
  assert.throws(() => repushTag(TAG, { cwd: checkout }));
  assert.equal(git(origin, "rev-parse", `refs/tags/${TAG}`), moved);
});
