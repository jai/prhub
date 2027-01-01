// jai/prhub#213: one-time codes stay out of Cloudflare Workers Logs.
//
// Workers Logs records each invocation's `request.url` with its query string, and redacts only parameters whose
// names contain auth, jwt, key, pass, pwd, secret or token
// (https://developers.cloudflare.com/workers/observability/logs/workers-logs/#invocation-logs). GitHub sends
// one-time codes in the query, in names that rule does not match:
// - `/auth/github/callback?code=&state=`: the hosted sign-in's OAuth code and the sign-in's id;
// - `/github/callback?code=&state=`: a self-host App manifest code (exchangeable for about an hour for the App's
//   private key and webhook secret) and SETUP_STATE;
// - `/auth/github/done?code=&state=`: the app's one-time handoff code, if a browser outside the app loads it.
// The first request's URL is logged whatever the Worker answers, so only the config can keep them out:
// `observability.redact_query_string` "Removes query strings from request URLs in both logs and traces"
// (same page, "Full observability configuration").
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { URL } from "node:url";
import { test } from "vitest";

const CONFIGS = [
  "../../../../deploy/hosted/wrangler.jsonc",
  "../../../../deploy/wrangler.template.jsonc",
];

/** The JSON in a JSONC file: comments and trailing commas removed, strings left alone. */
function parseJsonc(text: string): unknown {
  let out = "";
  let i = 0;
  while (i < text.length) {
    const char = text[i];
    if (char === '"') {
      const start = i;
      i += 1;
      while (i < text.length && text[i] !== '"') {
        i += text[i] === "\\" ? 2 : 1;
      }
      i += 1;
      out += text.slice(start, i);
    } else if (text.startsWith("//", i)) {
      while (i < text.length && text[i] !== "\n") {
        i += 1;
      }
    } else if (text.startsWith("/*", i)) {
      const end = text.indexOf("*/", i + 2);
      i = end === -1 ? text.length : end + 2;
    } else {
      out += char;
      i += 1;
    }
  }
  return JSON.parse(out.replace(/,(\s*[\]}])/g, "$1"));
}

function observabilityOf(path: string): Record<string, unknown> {
  const config = parseJsonc(readFileSync(new URL(path, import.meta.url), "utf8")) as {
    observability?: Record<string, unknown>;
  };
  assert.ok(config.observability, `${path} has an observability block`);
  return config.observability;
}

test("#213: every Worker config keeps Workers Logs on and drops query strings from logged URLs", () => {
  for (const path of CONFIGS) {
    const observability = observabilityOf(path);
    assert.equal(observability.enabled, true, `${path}: Workers Logs stays on`);
    assert.equal(
      observability.redact_query_string,
      true,
      `${path}: observability.redact_query_string keeps one-time codes out of logged request URLs`,
    );
  }
});

test("#213: the JSONC reader keeps // inside strings and drops comments and trailing commas", () => {
  assert.deepEqual(parseJsonc('{ "a": "https://x/*y*/", // note\n /* b */ "b": [1, 2,], }'), {
    a: "https://x/*y*/",
    b: [1, 2],
  });
});
