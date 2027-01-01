// jai/prhub#222: an Ask turn posted a review, then its other inline comments as separate `line` actions. Each `line`
// is a review of its own on GitHub, so the author got one notification per comment. A turn now sends one `line` at
// most and none after its review; the agent is told to put comments that go together in one review.
import assert from "node:assert/strict";
import { test } from "vitest";
import { actHandler, heldLine } from "../../replies.mjs";

const SHA = "a".repeat(40);
const line = (n) => ({
  kind: "line",
  body: `Move this (${n})`,
  commit: SHA,
  path: `src/f${n}.ts`,
  line: n,
  side: "RIGHT",
});
const review = { kind: "review", event: "COMMENT", body: "", commit: SHA, comments: [line(1)] };

test("testIssue222ALineAfterTheTurnsReviewIsNotSent", async () => {
  const sent = [];
  const live = async (asked) => {
    sent.push(asked.action);
    return { text: "posted", isError: false };
  };
  const act = actHandler(() => assert.fail("live calls don't queue"), live);
  assert.equal((await act({ action: review })).isError, false);
  for (const n of [2, 3, 4]) {
    const answer = await act({ action: line(n) });
    assert.equal(answer.isError, true, `line ${n} is held`);
    assert.match(answer.content[0].text, /already submitted/);
  }
  assert.deepEqual(sent, [review], "only the review reached GitHub: one notification");
});

test("testIssue222ASecondLineInATurnIsNotSentAndSaysToUseOneReview", async () => {
  const queued = [];
  const act = actHandler((one) => queued.push(one));
  assert.equal(
    (await act({ action: line(1) })).isError,
    false,
    "one standalone line comment still goes",
  );
  const second = await act({ action: line(2) });
  assert.equal(second.isError, true);
  assert.match(second.content[0].text, /"kind":"review"/);
  assert.match(second.content[0].text, /pending_add/);
  assert.deepEqual(queued, [line(1)]);
});

test("testIssue222PendingCommentsAndOtherActionsAreNotHeld", () => {
  const pendingAdd = {
    kind: "pending_add",
    pullRequest: "PR_1",
    path: "a.ts",
    line: 1,
    side: "RIGHT",
    body: "x",
  };
  assert.equal(
    heldLine(pendingAdd, ["pending_add", "pending_add"]),
    null,
    "pending comments go out together",
  );
  assert.equal(heldLine({ kind: "comment", body: "x" }, ["review"]), null);
  assert.equal(heldLine({ kind: "reply", thread: "T", body: "x" }, ["review", "line"]), null);
  assert.match(heldLine(line(1), ["pending_submit"]), /already submitted/);
  assert.equal(heldLine(line(1), []), null);
});
