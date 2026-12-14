import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";
import { describeBuilds, latestFile, publish, recentBuilds, stuck, SUBMIT_GRACE_MS } from "./app-latest.mjs";

test("App Store Connect's builds, with their version and where testers can install them", async () => {
  const document = {
    data: [
      { attributes: { version: "214" }, relationships: {
        preReleaseVersion: { data: { type: "preReleaseVersions", id: "v1" } },
        buildBetaDetail: { data: { type: "buildBetaDetails", id: "d214" } } } },
      { attributes: { version: "198" }, relationships: {
        preReleaseVersion: { data: { type: "preReleaseVersions", id: "v1" } },
        buildBetaDetail: { data: { type: "buildBetaDetails", id: "d198" } } } },
    ],
    included: [
      { type: "preReleaseVersions", id: "v1", attributes: { version: "1.0" } },
      { type: "buildBetaDetails", id: "d214",
        attributes: { internalBuildState: "IN_BETA_TESTING", externalBuildState: "READY_FOR_BETA_SUBMISSION" } },
      { type: "buildBetaDetails", id: "d198",
        attributes: { internalBuildState: "IN_BETA_TESTING", externalBuildState: "IN_BETA_TESTING" } },
    ],
  };
  const paths = [];
  const builds = await recentBuilds(async (method, path) => {
    paths.push(`${method} ${path}`);
    return document;
  });
  assert.match(
    paths[0],
    /^GET builds\?filter\[app\]=6831601628&filter\[preReleaseVersion\.platform\]=IOS&filter\[processingState\]=VALID&filter\[expired\]=false/,
  );
  assert.deepEqual(builds.map(({ version, build, internal, external, externalState }) =>
    ({ version, build, internal, external, externalState })), [
    { version: "1.0", build: "214", internal: true, external: false, externalState: "READY_FOR_BETA_SUBMISSION" },
    { version: "1.0", build: "198", internal: true, external: true, externalState: "IN_BETA_TESTING" },
  ]);
});

test("each group's newest build by number, not by upload", () => {
  const text = latestFile([
    { version: "1.0", build: "99", internal: true, external: true },
    { version: "1.1", build: "214", internal: true, external: false },
    { version: "1.0", build: "198", internal: true, external: true },
    { version: "1.1", build: "220", internal: false, external: false },
  ]);
  assert.deepEqual(JSON.parse(text), {
    internal: { version: "1.1", build: "214" }, public: { version: "1.0", build: "198" },
    publicPending: { version: "1.1", build: "220", state: "UNKNOWN" },
  });
  assert.equal(latestFile([]), "{}\n");
});

/** A fake GitHub that keeps the branch's file. */
function fakeGitHub(file) {
  const calls = [];
  const github = async (method, path, body) => {
    calls.push(`${method} ${path.split("?")[0]}`);
    if (method === "GET" && path.startsWith("contents/")) {
      return file === undefined ? null : { sha: "s1", content: Buffer.from(file).toString("base64") };
    }
    if (method === "GET" && path.startsWith("git/ref/")) return null;
    if (method === "PUT") {
      assert.equal(body.branch, "ci/app-latest");
      assert.equal(body.sha, "s1");
      file = Buffer.from(body.content, "base64").toString("utf8");
      return {};
    }
    if (path === "git/trees") return { sha: "t1" };
    if (path === "git/commits") {
      assert.deepEqual(body.parents, []);
      return { sha: "c1" };
    }
    if (path === "git/refs") {
      assert.deepEqual(body, { ref: "refs/heads/ci/app-latest", sha: "c1" });
      return {};
    }
    throw new Error(`unexpected ${method} ${path}`);
  };
  return { github, calls, file: () => file };
}

test("written only when it changed, and the branch made when it is missing", async () => {
  const same = fakeGitHub("{}\n");
  assert.equal(await publish(same.github, "{}\n"), "unchanged");
  assert.deepEqual(same.calls, ["GET contents/app-latest.json"]);

  const changed = fakeGitHub("{}\n");
  assert.equal(await publish(changed.github, '{"public":{}}\n'), "updated");
  assert.equal(changed.file(), '{"public":{}}\n');

  const missing = fakeGitHub(undefined);
  assert.equal(await publish(missing.github, "{}\n"), "created");
  assert.deepEqual(missing.calls,
    ["GET contents/app-latest.json", "POST git/trees", "POST git/commits", "GET git/ref/heads/ci/app-latest", "POST git/refs"]);
});

test("each build's external state, review and external groups, from App Store Connect (#168)", async () => {
  const document = {
    data: [
      { id: "b355", attributes: { version: "355", uploadedDate: "2026-12-14T08:24:59-08:00" }, relationships: {
        preReleaseVersion: { data: { type: "preReleaseVersions", id: "v5" } },
        buildBetaDetail: { data: { type: "buildBetaDetails", id: "d355" } },
        betaAppReviewSubmission: { data: { type: "betaAppReviewSubmissions", id: "r355" } },
        betaGroups: { data: [{ type: "betaGroups", id: "gi" }] } } },
      { id: "b352", attributes: { version: "352", uploadedDate: "2026-12-12T11:22:30-08:00" }, relationships: {
        preReleaseVersion: { data: { type: "preReleaseVersions", id: "v2" } },
        buildBetaDetail: { data: { type: "buildBetaDetails", id: "d352" } },
        betaAppReviewSubmission: { data: { type: "betaAppReviewSubmissions", id: "r352" } },
        betaGroups: { data: [{ type: "betaGroups", id: "gi" }, { type: "betaGroups", id: "gp" }] } } },
    ],
    included: [
      { type: "preReleaseVersions", id: "v5", attributes: { version: "0.59.5" } },
      { type: "preReleaseVersions", id: "v2", attributes: { version: "0.59.2" } },
      { type: "buildBetaDetails", id: "d355",
        attributes: { internalBuildState: "IN_BETA_TESTING", externalBuildState: "WAITING_FOR_BETA_REVIEW" } },
      { type: "buildBetaDetails", id: "d352",
        attributes: { internalBuildState: "IN_BETA_TESTING", externalBuildState: "IN_BETA_TESTING" } },
      { type: "betaAppReviewSubmissions", id: "r355",
        attributes: { betaReviewState: "WAITING_FOR_REVIEW", submittedDate: "2026-12-14T16:40:00Z" } },
      { type: "betaAppReviewSubmissions", id: "r352",
        attributes: { betaReviewState: "APPROVED", submittedDate: "2026-12-12T19:40:00Z" } },
      { type: "betaGroups", id: "gi", attributes: { name: "Internal", isInternalGroup: true } },
      { type: "betaGroups", id: "gp", attributes: { name: "Public", isInternalGroup: false } },
    ],
  };
  let path;
  const builds = await recentBuilds(async (_method, asked) => {
    path = asked;
    return document;
  });
  assert.match(path, /include=preReleaseVersion,buildBetaDetail,betaGroups,betaAppReviewSubmission/);
  assert.deepEqual(builds.map(({ build, externalState, review, submitted, externalGroups }) =>
    ({ build, externalState, review, submitted, externalGroups })), [
    { build: "355", externalState: "WAITING_FOR_BETA_REVIEW", review: "WAITING_FOR_REVIEW",
      submitted: "2026-12-14T16:40:00Z", externalGroups: [] },
    { build: "352", externalState: "IN_BETA_TESTING", review: "APPROVED",
      submitted: "2026-12-12T19:40:00Z", externalGroups: ["Public"] },
  ]);
  assert.deepEqual(describeBuilds(builds), [
    "0.59.5 (355) uploaded=2026-12-14T08:24:59-08:00 external=WAITING_FOR_BETA_REVIEW review=WAITING_FOR_REVIEW "
      + "submitted=2026-12-14T16:40:00Z externalGroups=none",
    "0.59.2 (352) uploaded=2026-12-12T11:22:30-08:00 external=IN_BETA_TESTING review=APPROVED "
      + "submitted=2026-12-12T19:40:00Z externalGroups=Public",
  ]);
});

/** A build as recentBuilds returns it. */
function build(number, externalState, uploaded = "2026-12-14T00:00:00Z") {
  return { version: `0.59.${number - 350}`, build: String(number), internal: true,
    external: externalState === "IN_BETA_TESTING", externalState, uploaded };
}

test("publicPending is the newest build external testers still wait for, with its state (#168)", () => {
  const waiting = JSON.parse(latestFile([
    build(353, "WAITING_FOR_BETA_REVIEW"), build(355, "WAITING_FOR_BETA_REVIEW"), build(354, "IN_BETA_REVIEW"),
    build(352, "IN_BETA_TESTING"),
  ]));
  assert.deepEqual(waiting.public, { version: "0.59.2", build: "352" });
  assert.deepEqual(waiting.publicPending, { version: "0.59.5", build: "355", state: "WAITING_FOR_BETA_REVIEW" });

  const caughtUp = JSON.parse(latestFile([build(352, "IN_BETA_TESTING"), build(351, "WAITING_FOR_BETA_REVIEW")]));
  assert.equal(caughtUp.publicPending, undefined, "an older build still in review is not waited for");
});

test("the newest waiting build fails the run when rejected or never submitted; in review it does not (#168)", () => {
  const now = Date.parse("2026-12-14T12:00:00Z");
  const old = new Date(now - SUBMIT_GRACE_MS - 60_000).toISOString();
  const fresh = new Date(now - 10 * 60_000).toISOString();
  const published = build(352, "IN_BETA_TESTING", old);
  assert.deepEqual(stuck([build(353, "BETA_REJECTED", fresh), published], now),
    ["0.59.3 (353) was rejected by Beta App Review"]);
  assert.deepEqual(stuck([build(353, "READY_FOR_BETA_SUBMISSION", old), published], now),
    ["0.59.3 (353) is READY_FOR_BETA_SUBMISSION: it was not sent to Beta App Review 2 h after upload"]);
  assert.deepEqual(stuck([build(353, "MISSING_EXPORT_COMPLIANCE", null), published], now),
    ["0.59.3 (353) is MISSING_EXPORT_COMPLIANCE: it was not sent to Beta App Review, upload time unknown"],
    "an unknown upload time does not hide an unsent build");
  assert.deepEqual(stuck([build(353, "READY_FOR_BETA_SUBMISSION", fresh), published], now), [],
    "Xcode Cloud gets two hours to submit it");
  assert.deepEqual(stuck([build(353, "WAITING_FOR_BETA_REVIEW", old), published], now), []);
  assert.deepEqual(stuck([build(353, "IN_BETA_REVIEW", old), published], now), []);
  assert.deepEqual(stuck([published, build(351, "BETA_REJECTED", old)], now), [], "older than the public build");
  assert.deepEqual(stuck([build(354, "WAITING_FOR_BETA_REVIEW", old), build(353, "BETA_REJECTED", old), published], now),
    [], "a newer release supersedes a stuck build");
  assert.deepEqual(stuck([build(353, "BETA_REJECTED", old)], now), ["0.59.3 (353) was rejected by Beta App Review"],
    "with no public build at all");
});

test("a dispatch off main is a dry run, so only main writes ci/app-latest (#168)", () => {
  const workflow = readFileSync(new URL("../.github/workflows/notify-update-available.yml", import.meta.url), "utf8");
  assert.match(workflow,
    /if \[ "\$WRITE" = true \]; then node release\/app-latest\.mjs; else node release\/app-latest\.mjs --dry-run; fi/);
  assert.match(workflow, /WRITE: \$\{\{ github\.ref == 'refs\/heads\/main' \}\}/);
  assert.equal(workflow.match(/node release\/app-latest\.mjs/g).length, 2, "no other run of the notifier");
});
