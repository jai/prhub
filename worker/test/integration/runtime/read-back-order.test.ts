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

test("issue109 a write's read-back that finishes after a newer one leaves the newer row", async () => {
  const index = prIndex(env as unknown as Env);
  const id = prId(repo, 109);
  const title = async () => (await index.rows()).prs.find((row) => row.number === 109)?.title;
  await index.applyWritten(id, written("second write", "2027-01-02T10:00:05Z"));
  await index.applyWritten(id, written("first write", "2027-01-02T10:00:01Z"));
  expect(await title()).toBe("second write");
  await index.applyWritten(id, written("third write", "2027-01-02T10:00:05Z"));
  expect(await title()).toBe("third write");
  await index.applyWritten(id, written("fourth write", "2027-01-02T10:00:09Z"));
  expect(await title()).toBe("fourth write");
});
