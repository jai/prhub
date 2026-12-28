#!/usr/bin/env node
// Runs the apple-lint release that .apple-lint.json pins. The download is checked against the pinned SHA-256 and kept
// in ~/.cache/apple-lint. Adapted from bin/launch.mjs in https://github.com/jai/apple-lint.
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join } from "node:path";

const root = join(import.meta.dirname, "..");
const { version, sha256 } = JSON.parse(readFileSync(join(root, ".apple-lint.json"), "utf8"));
if (!/^v\d+\.\d+\.\d+$/.test(version) || !/^[0-9a-f]{64}$/.test(sha256)) {
  throw new Error(
    '.apple-lint.json: pin "version" (vX.Y.Z) and "sha256" (SHA256SUMS of that release)',
  );
}
const matches = (bytes, expected) => createHash("sha256").update(bytes).digest("hex") === expected;

async function download(url, expected) {
  const response = await fetch(url);
  if (!response.ok) throw new Error(`${url}: HTTP ${response.status}`);
  const bytes = Buffer.from(await response.arrayBuffer());
  if (!matches(bytes, expected)) throw new Error(`${url}: SHA-256 mismatch`);
  return bytes;
}

// The checker checksum in .apple-lint.json covers only bin/apple-lint.mjs.
// To upgrade, bump that pin and the versions and upstream SHA-256 values below.
// Run `mise exec node@24 -- node scripts/apple-lint.mjs --update-swiftlint`
// and commit both regenerated files with the pins.
const swiftLint = {
  version: "v1.2.0",
  common: "09ca7473b6f25c57bbf1ac5bd42212370c6800a8b3c6a73a43c5457e2023e15a",
  networkingVersion: "v0.4.0",
  hosts: "4a0c702a5117da3a2cf969866c409b3fa0562cdad33cbd84d850c148ab9ad9fb",
};

function readConfig(path) {
  if (!existsSync(join(root, path))) {
    throw new Error(`SwiftLint: missing ${path}. Restore the checked-in config before linting.`);
  }
  return readFileSync(join(root, path));
}

async function swiftLintConfig(update) {
  if (version !== swiftLint.version) {
    throw new Error(`SwiftLint: .apple-lint.json pins ${version}, but the shared rules pin ${swiftLint.version}`);
  }
  const dir = join(root, ".swiftlint");
  const common = join(dir, "common-networking.yml");
  const hosts = join(dir, "hosts.yml");
  const remote = "https://raw.githubusercontent.com/jai";
  const commonURL = `${remote}/apple-lint/${version}/swiftlint/common-networking.yml`;
  const hostsURL = `${remote}/durable-networking/${swiftLint.networkingVersion}/swiftlint/hosts.yml`;
  const upstreamParent = `parent_config: ${hostsURL}`;
  const localParent = "parent_config: hosts.yml";

  if (update) {
    const shared = await download(commonURL, swiftLint.common);
    const networking = await download(hostsURL, swiftLint.hosts);
    if (!shared.toString().includes(upstreamParent)) {
      throw new Error(`SwiftLint: expected ${upstreamParent} in ${commonURL}`);
    }
    mkdirSync(dir, { recursive: true });
    writeFileSync(hosts, networking);
    writeFileSync(common, shared.toString().replace(upstreamParent, localParent));
  }

  const config = readConfig(".swiftlint.yml").toString();
  const parents = config.match(/^\s*(?:parent|child)_config:.*$/gm) ?? [];
  if (parents.length !== 1 || parents[0].trim() !== "parent_config: .swiftlint/common-networking.yml") {
    throw new Error("SwiftLint: .swiftlint.yml must use .swiftlint/common-networking.yml as its only parent");
  }
  // Restore the upstream URL in memory so the pin is the hash of the released file.
  const shared = readConfig(".swiftlint/common-networking.yml").toString();
  if (!shared.includes(localParent) || !matches(shared.replace(localParent, upstreamParent), swiftLint.common)) {
    throw new Error(`SwiftLint: .swiftlint/common-networking.yml does not match the ${version} SHA-256`);
  }
  if (!matches(readConfig(".swiftlint/hosts.yml"), swiftLint.hosts)) {
    throw new Error(`SwiftLint: .swiftlint/hosts.yml does not match the ${swiftLint.networkingVersion} SHA-256`);
  }
}

const mode = process.argv[2];
if (mode === "--check-swiftlint" || mode === "--update-swiftlint") {
  await swiftLintConfig(mode === "--update-swiftlint");
} else {
  await runAppleLint();
}

async function runAppleLint() {
  const file = join(
    process.env.XDG_CACHE_HOME ?? join(homedir(), ".cache"),
    "apple-lint",
    version,
    "apple-lint.mjs",
  );

  if (!existsSync(file) || !matches(readFileSync(file), sha256)) {
    const url = `https://raw.githubusercontent.com/jai/apple-lint/${version}/bin/apple-lint.mjs`;
    const bytes = await download(url, sha256);
    mkdirSync(dirname(file), { recursive: true });
    writeFileSync(`${file}.${process.pid}`, bytes);
    renameSync(`${file}.${process.pid}`, file);
  }
  const { status } = spawnSync(process.execPath, [file, "--root", root, ...process.argv.slice(2)], {
    stdio: "inherit",
  });
  process.exitCode = status ?? 1;
}
