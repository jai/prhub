#!/usr/bin/env node
// Publishes the newest PRHub build each TestFlight group can install, for the Workers' GET /device/config `app_latest`
// (docs/api.md) and the app's "Update available". Run every hour by .github/workflows/notify-update-available.yml:
//   node release/app-latest.mjs [--dry-run]
// It asks App Store Connect for PRHub's processed, unexpired builds: `internal` is the newest internal testers can
// install (every build, as release builds go to the Internal group too), `public` the newest external testers can
// (the Public group, once Beta App Review approved it). It writes them to app-latest.json on the branch ci/app-latest,
// which the Workers read (worker/src/app-latest.ts), and only when they changed, with `publicPending`, the build external
// testers wait for and its state. It logs each recent build's external state, and fails, after writing, when the newest
// build external testers wait for waits on a person rather than on Apple (stuck()).
// Needs ASC_KEY_P8 (the .p8 key's PEM text), ASC_KEY_ID and ASC_ISSUER_ID, and, to write, GITHUB_TOKEN with contents
// write and GITHUB_REPOSITORY. --dry-run prints the file and writes nothing. Exits non-zero when an API fails or a build
// is stuck.
import { createPrivateKey, sign } from "node:crypto";
import { fileURLToPath } from "node:url";

const API = "https://api.appstoreconnect.apple.com/v1/";

/** GitHub's REST API for this repo: null on a 404, the parsed body otherwise; throws on any other failure. */
function githubClient({ token, repository, fetchImpl = fetch }) {
  return async function github(method, path, body) {
    const response = await fetchImpl(`https://api.github.com/repos/${repository}/${path}`, {
      method,
      headers: {
        Authorization: `Bearer ${token}`,
        Accept: "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
        ...(body ? { "Content-Type": "application/json" } : {}),
      },
      body: body ? JSON.stringify(body) : undefined,
    });
    if (response.status === 404) return null;
    const text = await response.text();
    if (!response.ok) throw new Error(`${method} ${path}: HTTP ${response.status} ${text}`);
    return JSON.parse(text);
  };
}

function base64URL(data) {
  return Buffer.from(data).toString("base64url");
}

/** An App Store Connect API token (ES256 JWT, 10 minutes) from the .p8 key. */
export function token({ keyPEM, keyID, issuerID, now = Math.floor(Date.now() / 1000) }) {
  const header = base64URL(JSON.stringify({ alg: "ES256", kid: keyID, typ: "JWT" }));
  const claims = base64URL(JSON.stringify({ iss: issuerID, iat: now, exp: now + 600, aud: "appstoreconnect-v1" }));
  const signature = sign("sha256", Buffer.from(`${header}.${claims}`), {
    key: createPrivateKey(keyPEM),
    dsaEncoding: "ieee-p1363",
  });
  return `${header}.${claims}.${base64URL(signature)}`;
}

/** A small App Store Connect client: `request(method, path, body?)` returns the parsed JSON document. */
export function client({ keyPEM, keyID, issuerID, fetchImpl = fetch }) {
  return async function request(method, path, body) {
    const response = await fetchImpl(path.startsWith("https://") ? path : API + path, {
      method,
      headers: {
        Authorization: `Bearer ${token({ keyPEM, keyID, issuerID })}`,
        ...(body ? { "Content-Type": "application/json" } : {}),
      },
      body: body ? JSON.stringify(body) : undefined,
    });
    const text = await response.text();
    if (!response.ok) throw new Error(`${method} ${path}: HTTP ${response.status} ${text}`);
    return JSON.parse(text);
  };
}

/** PRHub's App Store Connect app. */
export const APP_ID = "6831601628";
export const BRANCH = "ci/app-latest";
export const PATH = "app-latest.json";
const AVAILABLE = "IN_BETA_TESTING";

/**
 * PRHub's processed, unexpired iPhone and iPad builds: { version, build, internal, external }, from App Store Connect.
 * The Mac's builds have numbers of their own from the same sequence, so they are left out: a newer Mac build would tell
 * every phone an update is waiting.
 */
export async function recentBuilds(request) {
  const query = [
    `filter[app]=${APP_ID}`, "filter[preReleaseVersion.platform]=IOS", "filter[processingState]=VALID",
    "filter[expired]=false", "sort=-uploadedDate",
    "limit=50", "include=preReleaseVersion,buildBetaDetail,betaGroups,betaAppReviewSubmission", "limit[betaGroups]=10",
    "fields[builds]=version,uploadedDate,preReleaseVersion,buildBetaDetail,betaGroups,betaAppReviewSubmission",
    "fields[preReleaseVersions]=version", "fields[buildBetaDetails]=internalBuildState,externalBuildState",
    "fields[betaGroups]=name,isInternalGroup", "fields[betaAppReviewSubmissions]=betaReviewState,submittedDate",
  ].join("&");
  const document = await request("GET", `builds?${query}`);
  const included = new Map((document.included ?? []).map((item) => [`${item.type}/${item.id}`, item.attributes]));
  const related = (build, name) => {
    const data = build.relationships?.[name]?.data;
    return data ? included.get(`${data.type}/${data.id}`) : undefined;
  };
  return document.data.map((build) => {
    const detail = related(build, "buildBetaDetail");
    const review = related(build, "betaAppReviewSubmission");
    const groups = (build.relationships?.betaGroups?.data ?? [])
      .map((group) => included.get(`${group.type}/${group.id}`))
      .filter((group) => group && !group.isInternalGroup)
      .map((group) => group.name);
    return {
      id: build.id,
      version: related(build, "preReleaseVersion")?.version ?? null,
      build: build.attributes.version,
      internal: detail?.internalBuildState === AVAILABLE,
      external: detail?.externalBuildState === AVAILABLE,
      externalState: detail?.externalBuildState ?? null,
      externalGroups: groups,
      review: review?.betaReviewState ?? null,
      submitted: review?.submittedDate ?? null,
      uploaded: build.attributes.uploadedDate ?? null,
    };
  });
}

/** One line per build for the job's log: version, number, dates, states and external group names; nothing secret. */
export function describeBuilds(builds, count = 8) {
  return builds.slice(0, count).map((build) => [
    `${build.version} (${build.build})`, `uploaded=${build.uploaded ?? "?"}`, `external=${build.externalState ?? "?"}`,
    `review=${build.review ?? "none"}`, `submitted=${build.submitted ?? "never"}`,
    `externalGroups=${build.externalGroups?.length ? build.externalGroups.join("+") : "none"}`,
  ].join(" "));
}

/** The newest build by number among those `group` can install: { version, build }, or undefined. */
function newestOf(builds, group) {
  return builds
    .filter((build) => build[group] && build.version && /^\d+$/.test(build.build))
    .sort((a, b) => Number(b.build) - Number(a.build))
    .map(({ version, build }) => ({ version, build }))[0];
}

/** Builds newer than the public one that external testers cannot install yet, newest first. */
function waiting(builds) {
  const published = newestOf(builds, "external");
  return builds
    .filter((build) => !build.external && build.version && /^\d+$/.test(build.build))
    .filter((build) => !published || Number(build.build) > Number(published.build))
    .sort((a, b) => Number(b.build) - Number(a.build));
}

/**
 * The file's text: `{internal?, public?, publicPending?}` in a fixed order so an unchanged one is equal. `publicPending`
 * is the newest build external testers are still waiting for, `{version, build, state}` with its externalBuildState
 * (WAITING_FOR_BETA_REVIEW while Apple's Beta App Review has it). The Workers read only `internal` and `public`.
 */
export function latestFile(builds) {
  const internal = newestOf(builds, "internal");
  const published = newestOf(builds, "external");
  const next = waiting(builds)[0];
  const pending = next && { version: next.version, build: next.build, state: next.externalState ?? "UNKNOWN" };
  return `${JSON.stringify({
    ...(internal ? { internal } : {}), ...(published ? { public: published } : {}),
    ...(pending ? { publicPending: pending } : {}),
  }, null, 2)}\n`;
}

/** How long Xcode Cloud gets to send a processed build to Beta App Review before an unsent one counts as stuck. */
export const SUBMIT_GRACE_MS = 2 * 60 * 60_000;

/**
 * The newest build external testers wait for, when it will not reach them without a person (jai/prhub#168): Apple
 * rejected it, or it was never sent to Beta App Review (Apple's limit of six submissions in 24 hours refuses the
 * submission, and the build stays READY_FOR_BETA_SUBMISSION), or it lacks its export compliance answer. Xcode Cloud
 * sends every build for review, so an unsent one counts only once SUBMIT_GRACE_MS has passed since its upload. Only
 * the newest counts: a newer release supersedes a stuck build. Returns one message, or none.
 */
export function stuck(builds, now = Date.now()) {
  const build = waiting(builds)[0];
  if (!build) return [];
  const name = `${build.version} (${build.build})`;
  const state = build.externalState;
  if (state === "BETA_REJECTED") return [`${name} was rejected by Beta App Review`];
  const unsent = state === "READY_FOR_BETA_SUBMISSION" || state === "MISSING_EXPORT_COMPLIANCE";
  const age = now - Date.parse(build.uploaded ?? "");
  if (!unsent || age < SUBMIT_GRACE_MS) return [];
  const when = Number.isNaN(age) ? ", upload time unknown" : ` ${Math.round(age / 3_600_000)} h after upload`;
  return [`${name} is ${state}: it was not sent to Beta App Review${when}`];
}

/**
 * Writes `text` to PATH on BRANCH unless it is there already. Makes the branch, with no parent, when it does not exist.
 * Returns "unchanged", "updated" or "created".
 */
export async function publish(github, text) {
  const current = await github("GET", `contents/${PATH}?ref=${encodeURIComponent(BRANCH)}`);
  if (current && Buffer.from(current.content ?? "", "base64").toString("utf8") === text) return "unchanged";
  const message = `chore(release): the newest TestFlight builds\n\n${text}`;
  if (current) {
    await github("PUT", `contents/${PATH}`, {
      message, branch: BRANCH, sha: current.sha, content: Buffer.from(text).toString("base64"),
    });
    return "updated";
  }
  const tree = await github("POST", "git/trees", { tree: [{ path: PATH, mode: "100644", type: "blob", content: text }] });
  const commit = await github("POST", "git/commits", { message, tree: tree.sha, parents: [] });
  const ref = await github("GET", `git/ref/heads/${BRANCH}`);
  if (ref) {
    await github("PATCH", `git/refs/heads/${BRANCH}`, { sha: commit.sha, force: true });
  } else {
    await github("POST", "git/refs", { ref: `refs/heads/${BRANCH}`, sha: commit.sha });
  }
  return "created";
}

async function main() {
  const args = process.argv.slice(2);
  if (args.some((arg) => arg !== "--dry-run")) {
    console.error("usage: node release/app-latest.mjs [--dry-run]");
    process.exit(2);
  }
  const dryRun = args.includes("--dry-run");
  const needed = ["ASC_KEY_P8", "ASC_KEY_ID", "ASC_ISSUER_ID", ...(dryRun ? [] : ["GITHUB_TOKEN", "GITHUB_REPOSITORY"])];
  for (const name of needed) {
    if (!process.env[name]) {
      console.error(`${name} is not set`);
      process.exit(2);
    }
  }
  const request = client({
    keyPEM: process.env.ASC_KEY_P8, keyID: process.env.ASC_KEY_ID, issuerID: process.env.ASC_ISSUER_ID,
  });
  const builds = await recentBuilds(request);
  for (const line of describeBuilds(builds)) console.error(line);
  const text = latestFile(builds);
  if (dryRun) {
    process.stdout.write(text);
  } else {
    const github = githubClient({ token: process.env.GITHUB_TOKEN, repository: process.env.GITHUB_REPOSITORY });
    console.log(`${await publish(github, text)}: ${JSON.stringify(JSON.parse(text))}`);
  }
  // After the file is written, so that a stuck build fails the run but never holds back the other builds.
  const problems = stuck(builds);
  for (const problem of problems) {
    console.error(`::error::${problem}. External testers will not get it until a person submits it in App Store `
      + "Connect or a newer release supersedes it.");
  }
  if (problems.length) process.exit(1);
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  main().catch((error) => {
    console.error(error.message);
    process.exit(1);
  });
}
