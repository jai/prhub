// jai/prhub#222: the Ask prompt tells the agent that inline comments that go together go in one review (its
// `comments`, or pending_add then pending_submit), because each `line` action notifies the PR's author by itself.
import assert from "node:assert/strict";
import { test } from "vitest";
import { askSubscriptionPrompt } from "../../src/ask-setup.ts";
import { repoOf } from "../../src/ids.ts";

test("testIssue222ThePromptPutsInlineCommentsThatGoTogetherInOneReview", () => {
  const prompt = askSubscriptionPrompt({
    reviewer: null,
    repo: repoOf("acme/app"),
    number: 7,
    pr: null,
    reach: "wide",
  });
  assert.match(prompt, /Inline comments that go together .* go in one `review`'s `comments`/);
  assert.match(
    prompt,
    /`pending_add` and sent with `pending_submit`, so the author gets one notification/,
  );
  assert.match(prompt, /`line` is one standalone comment that notifies the author by itself/);
  assert.match(prompt, /a submitted review takes no more comments/);
});
