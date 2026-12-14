import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

const config = fileURLToPath(new URL("../cliff.toml", import.meta.url));

test("a FeedbackKit-only lockfile update cuts a patch for iOS and PRKit", (t) => {
  const cwd = mkdtempSync(join(tmpdir(), "candidate-version-"));
  t.after(() => rmSync(cwd, { recursive: true, force: true }));
  const git = (...args) => execFileSync("git", args, { cwd });
  git("init", "--quiet", "--template=");
  git("config", "user.name", "Release fixture");
  git("config", "user.email", "fixture@example.com");
  git("config", "commit.gpgSign", "false");
  git("config", "tag.gpgSign", "false");

  mkdirSync(join(cwd, "app"));
  mkdirSync(join(cwd, "worker"));
  writeFileSync(join(cwd, "worker", "package.json"), "{}\n");
  const pin = (message, contents) => {
    writeFileSync(join(cwd, "Package.resolved"), contents);
    writeFileSync(join(cwd, "app", "Package.resolved"), contents);
    git("add", ".");
    git("commit", "--quiet", "-m", message);
  };
  pin("fix: last release", "initial pins\n");
  for (const tag of ["ios-v0.59.2", "v0.59.2", "worker-v0.52.3"]) git("tag", tag);

  const next = (prefix, ...paths) => execFileSync("git-cliff", [
    "--config", config, "--unreleased", "--bumped-version",
    "--tag-pattern", `^${prefix}[0-9]+\\.[0-9]+\\.[0-9]+$`,
    ...paths.flatMap((path) => ["--include-path", path]),
  ], { cwd, encoding: "utf8" }).trim();
  const nextIOS = () => next("ios-v", "app/**", "Package.resolved");

  pin("chore(deps): update dependency jai/durable-networking to v0.13.0", "networking pin update\n");
  assert.equal(nextIOS(), "ios-v0.59.2", "ordinary dependency chores are skipped");

  pin("chore(deps): update dependency jai/feedbackkit to v0.51.0 (#159)", "FeedbackKit pin update\n");
  assert.equal(nextIOS(), "ios-v0.59.3");
  assert.equal(next("v", "Package.resolved"), "v0.59.3");
  assert.equal(next("worker-v", "worker/**"), "worker-v0.52.3");
});
