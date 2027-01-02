import { env } from "cloudflare:workers";
import { expect, test } from "vitest";
import { type Env, prIndex } from "../../../src/env.ts";
import { rowStatus } from "../../../src/github.ts";
import { prId, repoOf, revisionOf, shaOf } from "../../../src/ids.ts";

const repo = repoOf("acme/read-back-order");

function written(title: string, updatedAt: string) {
  const head = shaOf("a".repeat(40));
  return {
    repo,
    number: 109,
    title,
    head,
    revision: revisionOf(head, "main"),
    updatedAt,
    version: updatedAt,
    detailVersion: updatedAt,
    status: rowStatus("mine", null, "none", "none", "unknown"),
  };
}

test("issue109 a write's read-back that finishes after a newer one leaves the newer row and the list as they were", async () => {
  const index = prIndex(env as unknown as Env);
  const id = prId(repo, 109);
  const title = async () => (await index.rows()).prs.find((row) => row.number === 109)?.title;
  const changedAt = async () => (await index.pushState()).changed_at;
  const later = () => new Promise((resolve) => setTimeout(resolve, 20));
  await index.applyWritten(id, written("second write", "2027-01-02T10:00:05Z"));
  const afterNewer = await changedAt();
  await later();
  await index.applyWritten(id, written("first write", "2027-01-02T10:00:01Z"));
  expect(await title()).toBe("second write");
  // A skipped read-back changed nothing, so the list's change time stays put and phones fetch nothing.
  expect(await changedAt()).toBe(afterNewer);
  await index.applyWritten(id, written("third write", "2027-01-02T10:00:05Z"));
  expect(await title()).toBe("third write");
  expect(await changedAt()).toBeGreaterThan(afterNewer);
  await index.applyWritten(id, written("fourth write", "2027-01-02T10:00:09Z"));
  expect(await title()).toBe("fourth write");
});
