import assert from "node:assert/strict";
import { test } from "vitest";
import { askChatPrOfKey } from "../../src/ask-index.ts";

test("askChatPrOfKey parses self-hosted and hosted ask keys and rejects everything else", () => {
  assert.equal(askChatPrOfKey("ask/acme/web/42.json", ""), "acme/web#42");
  assert.equal(askChatPrOfKey("users/99/ask/acme/api/7.json", "users/99/"), "acme/api#7");
  assert.equal(askChatPrOfKey("users/98/ask/acme/api/7.json", "users/99/"), null);
  assert.equal(askChatPrOfKey("ask-sessions/acme/web/42.json", ""), null);
  assert.equal(askChatPrOfKey("acme/web/42/detail/v1.json", ""), null);
  assert.equal(askChatPrOfKey("ask/acme/web/0.json", ""), null);
});
