/**
 * Live architecture map (`GET /about`) and sanitized status API (`GET /about/status.json`).
 *
 * Strictly public-safe: exposes operational build states, feature readiness, rate-limit policy
 * defaults, and aggregate counts only — never user logins, repo names, PR titles, emails, tokens,
 * or private identifiers.
 */

import { makesAnswers } from "./agent-container.ts";
import { pushMode } from "./apns.ts";
import { askConfigured, featureKitConfigured } from "./config.ts";
import { type Env, isSet } from "./env.ts";
import { durationOf, gitHubReserveOf, LimitName, limitsOf } from "./limits.ts";

export type ComponentBuildState = "live" | "standby" | "unbuilt";

export interface SearchIndexStats {
  enabled: boolean;
  indexed_prs: number;
  indexed_repos: number;
  storage: "d1-fts5" | "planned";
}

export interface AboutStatus {
  now_ms: number;
  mode: "hosted" | "self-hosted";
  features: {
    webhooks: boolean;
    ai_chat: boolean;
    key_lines: boolean;
    push: boolean;
    feedbackkit: boolean;
    search_index: boolean;
  };
  rate_limits: {
    reserve_percent: number;
    reserve_minimum: number;
    poll_interval_minutes: number;
  };
  search: SearchIndexStats;
  components: Record<string, ComponentBuildState>;
  summary: {
    live: number;
    standby: number;
    planned: number;
  };
}

interface SearchCountRow {
  pr_count: number;
  repo_count: number;
}

async function readSearchStats(env: Env): Promise<SearchIndexStats> {
  const db = env.SEARCH_DB;
  if (!db) {
    return {
      enabled: false,
      indexed_prs: 0,
      indexed_repos: 0,
      storage: "planned",
    };
  }
  try {
    const row = await db
      .prepare(
        "SELECT COUNT(*) AS pr_count, COUNT(DISTINCT repo) AS repo_count FROM pr_search_items",
      )
      .first<SearchCountRow>();
    return {
      enabled: true,
      indexed_prs: Number(row?.pr_count) || 0,
      indexed_repos: Number(row?.repo_count) || 0,
      storage: "d1-fts5",
    };
  } catch {
    return {
      enabled: true,
      indexed_prs: 0,
      indexed_repos: 0,
      storage: "d1-fts5",
    };
  }
}

/** Computes the public-safe operational snapshot for `/about` and `/about/worldview`. */
export async function buildAboutStatus(env: Env, now: number): Promise<AboutStatus> {
  const mode = env.HOSTED?.trim() === "on" ? "hosted" : "self-hosted";
  const webhooks = isSet(env.WEBHOOK_SECRET);
  const keyLines = makesAnswers(env);
  const aiChat = keyLines || askConfigured(env);
  const push = pushMode(env) !== "none";
  const feedbackkit = featureKitConfigured(env);
  const limits = limitsOf(env);
  const reserve = gitHubReserveOf(limits);
  const search = await readSearchStats(env);

  const components: Record<string, ComponentBuildState> = {
    apps: "live",
    worker: "live",
    webhooks: webhooks ? "live" : "standby",
    do_storage: "live",
    ai_chat: aiChat ? "live" : "standby",
    push: push ? "live" : "standby",
    feedbackkit: feedbackkit ? "live" : "standby",
    search_d1: search.enabled ? "live" : "unbuilt",
    search_sync: search.enabled ? "live" : "unbuilt",
    search_tab: search.enabled ? "live" : "unbuilt",
  };

  let live = 0;
  let standby = 0;
  let planned = 0;
  for (const state of Object.values(components)) {
    if (state === "live") {
      live += 1;
    } else if (state === "standby") {
      standby += 1;
    } else {
      planned += 1;
    }
  }

  return {
    now_ms: now,
    mode,
    features: {
      webhooks,
      ai_chat: aiChat,
      key_lines: keyLines,
      push,
      feedbackkit,
      search_index: search.enabled,
    },
    rate_limits: {
      reserve_percent: Math.round(reserve.share * 100),
      reserve_minimum: reserve.floor,
      poll_interval_minutes: Math.round(durationOf(limits, LimitName.PollIntervalMinutes) / 60_000),
    },
    search,
    components,
    summary: { live, standby, planned },
  };
}

export async function aboutStatusResponse(env: Env, now: number): Promise<Response> {
  const status = await buildAboutStatus(env, now);
  return Response.json(status, {
    headers: {
      "Cache-Control": "no-store",
    },
  });
}

const ABOUT_HTML = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>PRHub — Live Architecture Map</title>
<style>
  :root {
    --bg: #f6f4ef;
    --surface: #fffdf9;
    --surface-2: #efece5;
    --border: #d6d1c7;
    --border-strong: #8a8378;
    --text: #1f2328;
    --text-dim: #4b5159;
    --accent: #1f4fbf;
    --accent-soft: rgba(31, 79, 191, 0.10);
    --live: #1d6b4a;
    --live-soft: rgba(29, 107, 74, 0.11);
    --standby: #9a4a00;
    --standby-soft: rgba(154, 74, 0, 0.12);
    --unbuilt: #7a7368;
    --unbuilt-bg: #efece5;
    --mono: ui-monospace, "SF Mono", "JetBrains Mono", Menlo, Consolas, monospace;
    --sans: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Segoe UI", sans-serif;
    --shadow: 0 8px 24px rgba(31, 35, 40, 0.07);
  }
  @media (prefers-color-scheme: dark) {
    :root:not([data-theme="light"]) {
      --bg: #1a1c1f;
      --surface: #222529;
      --surface-2: #2b2f34;
      --border: #3a3f46;
      --border-strong: #7d848d;
      --text: #dcdfe3;
      --text-dim: #aab0b8;
      --accent: #8db4ff;
      --accent-soft: rgba(141, 180, 255, 0.14);
      --live: #7fd3a8;
      --live-soft: rgba(127, 211, 168, 0.14);
      --standby: #f0b35a;
      --standby-soft: rgba(240, 179, 90, 0.15);
      --unbuilt: #8e96a0;
      --unbuilt-bg: #1f2226;
      --shadow: 0 10px 28px rgba(0, 0, 0, 0.34);
    }
  }
  :root[data-theme="dark"] {
    --bg: #1a1c1f;
    --surface: #222529;
    --surface-2: #2b2f34;
    --border: #3a3f46;
    --border-strong: #7d848d;
    --text: #dcdfe3;
    --text-dim: #aab0b8;
    --accent: #8db4ff;
    --accent-soft: rgba(141, 180, 255, 0.14);
    --live: #7fd3a8;
    --live-soft: rgba(127, 211, 168, 0.14);
    --standby: #f0b35a;
    --standby-soft: rgba(240, 179, 90, 0.15);
    --unbuilt: #8e96a0;
    --unbuilt-bg: #1f2226;
    --shadow: 0 10px 28px rgba(0, 0, 0, 0.34);
  }
  html { -webkit-text-size-adjust: 100%; text-size-adjust: 100%; }
  :root[data-size="large"] { font-size: 118%; }
  :root[data-size="huge"] { font-size: 136%; }
  * { box-sizing: border-box; }
  body {
    margin: 0;
    overflow-x: clip;
    font-family: var(--sans);
    font-size: 1.125rem;
    line-height: 1.55;
    color: var(--text);
    background-color: var(--bg);
    background-image: none;
    -webkit-font-smoothing: antialiased;
  }
  p, li { max-width: 68ch; }
  a:focus-visible, button:focus-visible { outline: 3px solid var(--accent); outline-offset: 3px; }

  .shell {
    max-width: 86rem;
    margin: 0 auto;
    padding: 0.9rem max(1.1rem, env(safe-area-inset-right, 0px)) 4rem max(1.1rem, env(safe-area-inset-left, 0px));
    display: flex;
    flex-direction: column;
    gap: 0.95rem;
  }
  header {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    justify-content: space-between;
    gap: 0.7rem 1rem;
    padding-bottom: 0.7rem;
    border-bottom: 1px solid var(--border);
  }
  .title-block { display: flex; flex-wrap: wrap; align-items: baseline; gap: 0.45rem 0.75rem; }
  h1 { margin: 0; font-size: 1.5rem; font-weight: 650; line-height: 1.25; }
  .controls { display: flex; flex-wrap: wrap; align-items: center; gap: 0.45rem; }
  .size-group {
    display: inline-flex;
    border: 1px solid var(--border-strong);
    border-radius: 8px;
    overflow: hidden;
    background: var(--surface);
  }
  .size-group button.btn { border: none; border-right: 1px solid var(--border); border-radius: 0; padding: 0.35rem 0.65rem; }
  .size-group button.btn:last-child { border-right: none; }
  button.btn, a.btn {
    font-family: var(--sans);
    font-size: 0.92rem;
    font-weight: 500;
    min-height: 2.5rem;
    padding: 0.35rem 0.8rem;
    border-radius: 8px;
    border: 1px solid var(--border-strong);
    background: var(--surface);
    color: var(--text);
    text-decoration: none;
    cursor: pointer;
    display: inline-flex;
    align-items: center;
    gap: 0.35rem;
  }
  button.btn:hover, a.btn:hover { border-color: var(--accent); color: var(--accent); }
  a.btn.primary, button.btn[aria-pressed="true"] {
    border-color: var(--accent);
    background: var(--accent-soft);
    color: var(--accent);
    font-weight: 650;
  }

  .pill {
    font-size: 0.85rem;
    font-weight: 650;
    padding: 0.14rem 0.55rem;
    border-radius: 6px;
    border: 1px solid var(--border);
    display: inline-flex;
    align-items: center;
    gap: 0.35rem;
    white-space: nowrap;
  }
  .pill.live { border-color: var(--live); color: var(--live); background: var(--live-soft); }
  .pill.standby { border-color: var(--standby); color: var(--standby); background: var(--standby-soft); }
  .pill.unbuilt { border-color: var(--unbuilt); color: var(--unbuilt); background: var(--unbuilt-bg); border-style: dashed; }
  .dot { width: 0.48rem; height: 0.48rem; border-radius: 50%; display: inline-block; background: currentColor; }

  .status-bar {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 0.45rem 1rem;
    padding: 0.6rem 0.95rem;
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: 10px;
    font-size: 0.94rem;
    font-variant-numeric: tabular-nums;
  }
  .sb-item { display: inline-flex; align-items: center; gap: 0.4rem; color: var(--text-dim); }
  .sb-item strong { color: var(--text); font-weight: 650; }
  .sb-sep { color: var(--border-strong); user-select: none; }
  .sb-time { margin-left: auto; color: var(--text-dim); font-size: 0.88rem; }

  .workspace {
    display: grid;
    grid-template-columns: minmax(0, 1fr) 23rem;
    gap: 1.1rem;
    align-items: start;
  }
  @media (max-width: 1120px) { .workspace { grid-template-columns: minmax(0, 1fr); } }

  .map-panel {
    min-width: 0;
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: 12px;
    padding: 0.9rem 1rem 1rem;
    box-shadow: var(--shadow);
    display: flex;
    flex-direction: column;
    gap: 0.7rem;
  }
  .diagram-toolbar {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    justify-content: space-between;
    gap: 0.5rem;
    padding-bottom: 0.55rem;
    border-bottom: 1px solid var(--border);
  }
  .diagram-title { font-size: 1.05rem; font-weight: 650; display: inline-flex; align-items: center; gap: 0.5rem; flex-wrap: wrap; }
  .canvas-frame {
    overflow-x: auto;
    border-radius: 8px;
    background: var(--bg);
    border: 1px solid var(--border);
    padding: 0.7rem;
  }
  svg#arch { display: block; width: 100%; min-width: 960px; height: auto; user-select: none; }

  .rank-label { font-family: var(--sans); font-size: 12.5px; font-weight: 700; fill: var(--text-dim); }
  .rank-rule { stroke: var(--border); stroke-width: 1.2; stroke-dasharray: 3 5; opacity: 0.75; }
  .boundary { fill: var(--surface-2); fill-opacity: 0.55; stroke: var(--border-strong); stroke-width: 1.6; stroke-dasharray: 7 5; rx: 12; }
  .boundary-tag { font-family: var(--sans); font-size: 12.5px; font-weight: 700; fill: var(--text-dim); }

  .edge { fill: none; stroke-width: 2.2; stroke-linecap: round; stroke-linejoin: round; }
  .edge-fwd { stroke: var(--accent); }
  .edge-live { stroke: var(--live); }
  .edge-unbuilt { stroke: var(--unbuilt); stroke-dasharray: 5 4; opacity: 0.75; }
  .edge-label {
    font-family: var(--sans);
    font-size: 11.5px;
    font-weight: 650;
    fill: var(--text-dim);
    paint-order: stroke;
    stroke: var(--bg);
    stroke-width: 5px;
    stroke-linejoin: round;
  }
  .edge-label.unbuilt { fill: var(--unbuilt); }

  .node { cursor: pointer; }
  .node rect.box { fill: var(--surface); stroke: var(--border-strong); stroke-width: 2; rx: 9; }
  .node:hover rect.box { stroke: var(--accent); stroke-width: 2.8; }
  .node.is-selected rect.box { stroke: var(--accent); stroke-width: 3.4; }
  .node.state-live rect.box { stroke: var(--live); stroke-width: 2.4; }
  .node.state-standby rect.box { stroke: var(--standby); stroke-width: 2.2; }
  .node.state-unbuilt rect.box { fill: url(#planned-hatch); stroke: var(--unbuilt); stroke-width: 1.8; stroke-dasharray: 6 4; }
  .node.state-unbuilt .n-title, .node.state-unbuilt .n-metric, .node.state-unbuilt .n-sub { fill: var(--unbuilt); }

  .node .n-kicker { font-family: var(--sans); font-size: 11px; font-weight: 650; fill: var(--text-dim); }
  .node .n-title { font-family: var(--sans); font-size: 15.5px; font-weight: 700; fill: var(--text); }
  .node .n-metric { font-family: var(--sans); font-size: 13px; font-weight: 600; fill: var(--text); }
  .node .n-sub { font-family: var(--sans); font-size: 12px; fill: var(--text-dim); }
  .node .chip-bg { rx: 5; }
  .node .chip-txt { font-family: var(--sans); font-size: 10.5px; font-weight: 700; }

  .map-legend {
    display: flex;
    flex-wrap: wrap;
    gap: 0.6rem 1.2rem;
    font-size: 0.9rem;
    color: var(--text-dim);
  }
  .legend-item { display: inline-flex; align-items: center; gap: 0.45rem; }
  .swatch-box { width: 1rem; height: 0.7rem; border-radius: 3px; display: inline-block; }
  .swatch-box.live { border: 2px solid var(--live); background: var(--live-soft); }
  .swatch-box.standby { border: 2px solid var(--standby); background: var(--standby-soft); }
  .swatch-box.unbuilt { border: 2px dashed var(--unbuilt); background: var(--unbuilt-bg); }

  aside.inspector {
    position: sticky;
    top: 1rem;
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: 12px;
    padding: 1.1rem;
    box-shadow: var(--shadow);
  }
  .ins-kicker { font-size: 0.88rem; font-weight: 600; color: var(--text-dim); margin: 0 0 0.25rem; }
  .ins-title { margin: 0.15rem 0 0.45rem; font-size: 1.22rem; font-weight: 650; line-height: 1.3; }
  .ins-summary { margin: 0 0 0.8rem; font-size: 0.96rem; color: var(--text-dim); }
  .kv { border-top: 1px solid var(--border); padding: 0.65rem 0; }
  .kv-label { font-size: 0.88rem; font-weight: 650; color: var(--text-dim); margin-bottom: 0.25rem; }
  .kv-val { font-size: 0.95rem; color: var(--text); overflow-wrap: anywhere; }
  .kv-val code, .card code { font-family: var(--mono); font-size: 0.88em; background: var(--surface-2); padding: 0.08rem 0.32rem; border-radius: 4px; }
  ul.checklist { list-style: none; padding: 0; margin: 0.25rem 0 0; font-size: 0.94rem; }
  ul.checklist li { display: flex; gap: 0.45rem; padding: 0.16rem 0; }
  ul.checklist li.todo { color: var(--unbuilt); }
  ul.checklist .mark { font-family: var(--mono); font-weight: 700; width: 1rem; flex-shrink: 0; }
  ul.checklist li.done .mark { color: var(--live); }

  .decisions {
    display: grid;
    grid-template-columns: repeat(3, minmax(0, 1fr));
    gap: 0.95rem;
  }
  @media (max-width: 980px) { .decisions { grid-template-columns: 1fr; } }
  .card {
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: 12px;
    padding: 1rem 1.15rem;
    box-shadow: var(--shadow);
    display: flex;
    flex-direction: column;
    gap: 0.45rem;
  }
  .card h2 { margin: 0; font-size: 1.12rem; font-weight: 650; }
  .card p { margin: 0; font-size: 0.96rem; color: var(--text-dim); }
  .card .verdict { font-size: 0.92rem; font-weight: 650; color: var(--live); }

  footer {
    display: flex;
    flex-wrap: wrap;
    justify-content: space-between;
    gap: 0.5rem;
    font-size: 0.9rem;
    color: var(--text-dim);
    padding-top: 0.4rem;
    border-top: 1px solid var(--border);
  }
</style>
</head>
<body>
<main class="shell">
  <header>
    <div class="title-block">
      <h1>PRHub — Live Architecture Map</h1>
      <span class="pill live" id="modePill"><span class="dot"></span>Checking…</span>
    </div>
    <div class="controls">
      <a class="btn primary" href="/about/worldview">30s Worldview →</a>
      <a class="btn" href="/about/status.json">status.json</a>
      <div class="size-group" role="group" aria-label="Text size">
        <button class="btn size-btn" data-size="normal" aria-pressed="true" type="button">A</button>
        <button class="btn size-btn" data-size="large" aria-pressed="false" type="button">A+</button>
        <button class="btn size-btn" data-size="huge" aria-pressed="false" type="button">A++</button>
      </div>
      <button class="btn" id="themeBtn" type="button">Theme</button>
      <button class="btn" id="refreshBtn" type="button">Refresh</button>
    </div>
  </header>

  <section class="status-bar" aria-label="Live operational summary">
    <span class="sb-item">Built <strong id="sbBuilt">…</strong></span>
    <span class="sb-sep">·</span>
    <span class="sb-item">Planned <strong id="sbPlanned">…</strong></span>
    <span class="sb-sep">·</span>
    <span class="sb-item">Webhooks <strong id="sbWebhooks">…</strong></span>
    <span class="sb-sep">·</span>
    <span class="sb-item">Search Index <strong id="sbSearch">…</strong></span>
    <span class="sb-sep">·</span>
    <span class="sb-item">Quota Reserve <strong id="sbReserve">…</strong></span>
    <span class="sb-time" id="sbUpdated">Syncing live status…</span>
  </section>

  <section class="workspace" aria-label="Architecture diagram and component inspector">
    <div class="map-panel">
      <div class="diagram-toolbar">
        <span class="diagram-title">Live System Topology · Click any component to inspect</span>
        <span class="pill unbuilt" id="searchBadge">PR Search · Planned</span>
      </div>
      <div class="canvas-frame">
        <svg id="arch" viewBox="0 0 1060 540" xmlns="http://www.w3.org/2000/svg" role="img" aria-label="PRHub live architecture map showing built and planned components">
          <defs>
            <pattern id="planned-hatch" width="10" height="10" patternUnits="userSpaceOnUse" patternTransform="rotate(35)">
              <rect width="10" height="10" fill="var(--unbuilt-bg)"/>
              <line x1="0" y1="0" x2="0" y2="10" stroke="var(--border)" stroke-width="2"/>
            </pattern>
            <marker id="arr-accent" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="6" markerHeight="6" orient="auto">
              <path d="M 0 1.5 L 8.5 5 L 0 8.5 z" fill="var(--accent)"/>
            </marker>
            <marker id="arr-live" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="6" markerHeight="6" orient="auto">
              <path d="M 0 1.5 L 8.5 5 L 0 8.5 z" fill="var(--live)"/>
            </marker>
            <marker id="arr-unbuilt" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="6" markerHeight="6" orient="auto">
              <path d="M 0 1.5 L 8.5 5 L 0 8.5 z" fill="var(--unbuilt)"/>
            </marker>
          </defs>

          <!-- Column ranks -->
          <text class="rank-label" x="24" y="24">1 · CLIENTS</text>
          <text class="rank-label" x="284" y="24">2 · EDGE WORKER &amp; GITHUB</text>
          <text class="rank-label" x="556" y="24">3 · STORAGE &amp; SEARCH INDEX</text>
          <text class="rank-label" x="828" y="24">4 · AI &amp; INTEGRATIONS</text>
          <line class="rank-rule" x1="256" y1="36" x2="256" y2="520"/>
          <line class="rank-rule" x1="528" y1="36" x2="528" y2="520"/>
          <line class="rank-rule" x1="800" y1="36" x2="800" y2="520"/>

          <!-- Search planned boundary -->
          <rect class="boundary" x="544" y="206" width="242" height="296"/>
          <text class="boundary-tag" x="558" y="228">Search Release 1 (D1 + FTS5)</text>

          <!-- Edges -->
          <path class="edge edge-fwd" d="M 232 108 L 284 108" marker-end="url(#arr-accent)"/>
          <text class="edge-label" x="236" y="98">HTTPS + Bearer</text>

          <path class="edge edge-live" d="M 398 182 L 398 228" marker-end="url(#arr-live)"/>
          <text class="edge-label" x="406" y="210">OAuth / Webhook</text>

          <path class="edge edge-fwd" d="M 508 108 L 556 108" marker-end="url(#arr-accent)"/>
          <text class="edge-label" x="514" y="98">SQLite DO / R2</text>

          <path class="edge edge-fwd" d="M 776 92 L 828 92" marker-end="url(#arr-accent)"/>
          <path class="edge edge-live" d="M 776 130 L 828 242" marker-end="url(#arr-live)"/>
          <path class="edge edge-fwd" d="M 508 152 L 828 394" marker-end="url(#arr-accent)"/>

          <!-- Search edges (dashed when planned, solid when live) -->
          <path class="edge edge-unbuilt" id="edgeSearchTab" d="M 232 300 L 284 146" marker-end="url(#arr-unbuilt)"/>
          <text class="edge-label unbuilt" id="lblSearchTab" x="234" y="250">GET /prs/search</text>

          <path class="edge edge-unbuilt" id="edgeWebhookSync" d="M 508 302 L 558 302" marker-end="url(#arr-unbuilt)"/>
          <text class="edge-label unbuilt" id="lblWebhookSync" x="512" y="292">Upsert</text>

          <path class="edge edge-unbuilt" id="edgeSyncD1" d="M 665 352 L 665 390" marker-end="url(#arr-unbuilt)"/>
          <text class="edge-label unbuilt" id="lblSyncD1" x="674" y="376">FTS5 index</text>

          <!-- Rank 1: Clients -->
          <g class="node state-live" data-id="apps" tabindex="0" role="button" aria-label="iOS and macOS App">
            <rect class="box" x="18" y="54" width="214" height="122"/>
            <text class="n-kicker" x="32" y="76">SWIFTUI · PRKIT</text>
            <rect class="chip-bg" data-chip-bg="apps" x="170" y="61" width="50" height="20" fill="var(--live-soft)"/>
            <text class="chip-txt" data-chip-txt="apps" x="195" y="75" text-anchor="middle" fill="var(--live)">LIVE</text>
            <text class="n-title" x="32" y="102">iOS &amp; macOS App</text>
            <text class="n-metric" id="mApps" x="32" y="126">Offline-first review UI</text>
            <text class="n-sub" x="32" y="148">Diffs · Key lines · Labels</text>
          </g>

          <g class="node state-unbuilt" data-id="search_tab" tabindex="0" role="button" aria-label="PR Search Tab">
            <rect class="box" x="18" y="244" width="214" height="118"/>
            <text class="n-kicker" x="32" y="266">IOS &amp; MACOS UI</text>
            <rect class="chip-bg" data-chip-bg="search_tab" x="152" y="251" width="68" height="20" fill="var(--unbuilt-bg)"/>
            <text class="chip-txt" data-chip-txt="search_tab" x="186" y="265" text-anchor="middle" fill="var(--unbuilt)">PLANNED</text>
            <text class="n-title" x="32" y="292">PR Search Tab</text>
            <text class="n-metric" id="mSearchTab" x="32" y="316">Not built yet (Release 1)</text>
            <text class="n-sub" x="32" y="338">Instant full-text PR lookup</text>
          </g>

          <!-- Rank 2: Worker & GitHub -->
          <g class="node state-live" data-id="worker" tabindex="0" role="button" aria-label="PRHub Worker">
            <rect class="box" x="284" y="54" width="224" height="128"/>
            <text class="n-kicker" x="298" y="76">CLOUDFLARE WORKER</text>
            <rect class="chip-bg" data-chip-bg="worker" x="446" y="61" width="50" height="20" fill="var(--live-soft)"/>
            <text class="chip-txt" data-chip-txt="worker" x="471" y="75" text-anchor="middle" fill="var(--live)">LIVE</text>
            <text class="n-title" x="298" y="102">PRHub API Worker</text>
            <text class="n-metric" id="mWorker" x="298" y="126">OAuth PKCE · Rate guards</text>
            <text class="n-sub" x="298" y="148">/prs · /repos · /device/config</text>
            <text class="n-sub" x="298" y="166">Per-user sealed tokens</text>
          </g>

          <g class="node state-live" data-id="webhooks" tabindex="0" role="button" aria-label="GitHub App and Webhooks">
            <rect class="box" x="284" y="232" width="224" height="136"/>
            <text class="n-kicker" x="298" y="254">GITHUB APP · HMAC-SHA256</text>
            <rect class="chip-bg" data-chip-bg="webhooks" x="446" y="239" width="50" height="20" fill="var(--live-soft)"/>
            <text class="chip-txt" data-chip-txt="webhooks" x="471" y="253" text-anchor="middle" fill="var(--live)">LIVE</text>
            <text class="n-title" x="298" y="280">POST /github/webhook</text>
            <text class="n-metric" id="mWebhooks" x="298" y="304">Visibility-routed deliveries</text>
            <text class="n-sub" x="298" y="326">Installation DO checks repo</text>
            <text class="n-sub" x="298" y="344">Zero-poll change detection</text>
          </g>

          <!-- Rank 3: Storage & Search -->
          <g class="node state-live" data-id="do_storage" tabindex="0" role="button" aria-label="Durable Objects and R2 Storage">
            <rect class="box" x="556" y="54" width="220" height="128"/>
            <text class="n-kicker" x="570" y="76">DURABLE OBJECTS + R2</text>
            <rect class="chip-bg" data-chip-bg="do_storage" x="714" y="61" width="50" height="20" fill="var(--live-soft)"/>
            <text class="chip-txt" data-chip-txt="do_storage" x="739" y="75" text-anchor="middle" fill="var(--live)">LIVE</text>
            <text class="n-title" x="570" y="102">PrIndex DO + R2</text>
            <text class="n-metric" id="mStorage" x="570" y="126">Per-user SQLite open queue</text>
            <text class="n-sub" x="570" y="148">R2 versioned diffs &amp; files</text>
            <text class="n-sub" x="570" y="166">UserAccount · Installation</text>
          </g>

          <g class="node state-unbuilt" data-id="search_sync" tabindex="0" role="button" aria-label="Webhook and Backfill Sync">
            <rect class="box" x="558" y="244" width="214" height="108"/>
            <text class="n-kicker" x="572" y="266">SYNC PIPELINE</text>
            <rect class="chip-bg" data-chip-bg="search_sync" x="692" y="251" width="68" height="20" fill="var(--unbuilt-bg)"/>
            <text class="chip-txt" data-chip-txt="search_sync" x="726" y="265" text-anchor="middle" fill="var(--unbuilt)">PLANNED</text>
            <text class="n-title" x="572" y="292">Webhook + Backfill</text>
            <text class="n-metric" id="mSearchSync" x="572" y="314">Not built yet (Release 1)</text>
            <text class="n-sub" x="572" y="334">Respects rate-limit.ts reserve</text>
          </g>

          <g class="node state-unbuilt" data-id="search_d1" tabindex="0" role="button" aria-label="D1 PR Search Index">
            <rect class="box" x="558" y="392" width="214" height="98"/>
            <text class="n-kicker" x="572" y="414">CLOUDFLARE D1 · SQLITE</text>
            <rect class="chip-bg" data-chip-bg="search_d1" x="692" y="399" width="68" height="20" fill="var(--unbuilt-bg)"/>
            <text class="chip-txt" data-chip-txt="search_d1" x="726" y="413" text-anchor="middle" fill="var(--unbuilt)">PLANNED</text>
            <text class="n-title" x="572" y="440">D1 PR Search (FTS5)</text>
            <text class="n-metric" id="mSearchD1" x="572" y="462">0 PRs indexed · Planned</text>
          </g>

          <!-- Rank 4: AI & Integrations -->
          <g class="node state-live" data-id="ai_chat" tabindex="0" role="button" aria-label="AI PR Chat and Key Lines">
            <rect class="box" x="828" y="54" width="214" height="118"/>
            <text class="n-kicker" x="842" y="76">AGENT CONTAINER + JOBS</text>
            <rect class="chip-bg" data-chip-bg="ai_chat" x="980" y="61" width="50" height="20" fill="var(--live-soft)"/>
            <text class="chip-txt" data-chip-txt="ai_chat" x="1005" y="75" text-anchor="middle" fill="var(--live)">LIVE</text>
            <text class="n-title" x="842" y="102">AI PR Chat &amp; Review</text>
            <text class="n-metric" id="mAi" x="842" y="126">Ask AI · Key lines · Rewrite</text>
            <text class="n-sub" x="842" y="148">Isolated per-PR jobs</text>
          </g>

          <g class="node state-live" data-id="push" tabindex="0" role="button" aria-label="APNs Push Notifications">
            <rect class="box" x="828" y="198" width="214" height="114"/>
            <text class="n-kicker" x="842" y="220">APNS · PUSH GATE</text>
            <rect class="chip-bg" data-chip-bg="push" x="980" y="205" width="50" height="20" fill="var(--live-soft)"/>
            <text class="chip-txt" data-chip-txt="push" x="1005" y="219" text-anchor="middle" fill="var(--live)">LIVE</text>
            <text class="n-title" x="842" y="246">Push &amp; Sync Wakes</text>
            <text class="n-metric" id="mPush" x="842" y="270">Review alerts · Silent wake</text>
            <text class="n-sub" x="842" y="292">30m dedupe &amp; SLA gate</text>
          </g>

          <g class="node state-live" data-id="feedbackkit" tabindex="0" role="button" aria-label="FeedbackKit Integration">
            <rect class="box" x="828" y="340" width="214" height="114"/>
            <text class="n-kicker" x="842" y="362">SERVICE BINDING</text>
            <rect class="chip-bg" data-chip-bg="feedbackkit" x="980" y="347" width="50" height="20" fill="var(--live-soft)"/>
            <text class="chip-txt" data-chip-txt="feedbackkit" x="1005" y="361" text-anchor="middle" fill="var(--live)">LIVE</text>
            <text class="n-title" x="842" y="388">FeedbackKit</text>
            <text class="n-metric" id="mFeedback" x="842" y="412">Direct signed token path</text>
            <text class="n-sub" x="842" y="434">In-app feedback threads</text>
          </g>
        </svg>
      </div>
      <div class="map-legend">
        <span class="legend-item"><span class="swatch-box live"></span>Built &amp; live</span>
        <span class="legend-item"><span class="swatch-box standby"></span>Built (optional / standby)</span>
        <span class="legend-item"><span class="swatch-box unbuilt"></span>Planned (gray — not built yet)</span>
      </div>
    </div>

    <aside class="inspector" aria-label="Component details">
      <p class="ins-kicker" id="insKicker">SELECTED COMPONENT</p>
      <h2 class="ins-title" id="insTitle">D1 PR Search Index (FTS5)</h2>
      <p class="ins-summary" id="insSummary">Click any box on the architecture map to inspect how it works, its live state, and its quota or storage model.</p>
      <div class="kv">
        <div class="kv-label">Status</div>
        <div class="kv-val" id="insStatus">Checking…</div>
      </div>
      <div class="kv">
        <div class="kv-label">Implementation</div>
        <div class="kv-val" id="insFiles">—</div>
      </div>
      <div class="kv">
        <div class="kv-label">Checklist</div>
        <ul class="checklist" id="insChecklist"></ul>
      </div>
    </aside>
  </section>

  <section class="decisions" aria-label="Search architecture decisions">
    <article class="card">
      <h2>1 · GitHub Rate Limiting &amp; Quota</h2>
      <div class="verdict">Per-user OAuth quota + automatic reserve guard</div>
      <p>Hosted mode uses each signed-in person's GitHub App user token (5,000 req/hr) so repository visibility always matches their own GitHub permissions. <code>rate-limit.ts</code> reserves <span id="decReserve">20% (min 200 req)</span> of the hour so background polling and search backfill pause cleanly (<code>low</code> backoff) before touching interactive requests.</p>
    </article>

    <article class="card">
      <h2>2 · Webhooks vs Polling</h2>
      <div class="verdict">Webhooks already live at POST /github/webhook</div>
      <p>HMAC-SHA256 verified deliveries already route per GitHub App installation through the <code>Installation</code> Durable Object. Release 1 extends webhook handling to upsert PR title, state, author, and <code>updated_at</code> into D1 in seconds at zero API cost; rate-limited backfill only seeds initial history.</p>
    </article>

    <article class="card">
      <h2>3 · Database: Cloudflare D1 vs Supabase</h2>
      <div class="verdict">Cloudflare D1 wins on cost, latency, and FTS5</div>
      <p>D1 is included in the existing Workers Paid plan (25B row reads/mo, 50M writes/mo, 5 GB storage — $0 marginal cost vs Supabase Pro at $25/mo or Free-tier pausing). Queries stay on the same Cloudflare edge with zero cross-cloud hop and native SQLite <code>FTS5</code> prefix search.</p>
    </article>
  </section>

  <footer>
    <span>Public-safe operational view: no user logins, repo names, PR titles, or credentials are exposed.</span>
    <span><a href="/about/worldview">30-Second Worldview</a> · <a href="/about/status.json">Raw Status JSON</a></span>
  </footer>
</main>

<script>
const NODES = {
  apps: {
    kicker: "CLIENT · SWIFTUI + PRKIT",
    title: "iOS & macOS App",
    summary: "Native iPhone, iPad, and Mac app backed by PRKit's offline-first local cache, diff renderer, key lines, quick labels, and universal link handling.",
    files: "app/PRHub · PRKit/Sources",
    checklist: [
      { done: true, text: "Offline-first PR queue & cached diffs" },
      { done: true, text: "Key lines, pending reviews & quick labels" },
      { done: true, text: "macOS native multi-window & universal links" }
    ]
  },
  search_tab: {
    kicker: "CLIENT · RELEASE 1",
    title: "PR Search Tab",
    summary: "Dedicated Search tab on iOS and macOS querying GET /prs/search against the user's synced D1 FTS5 index, opening any open, merged, or closed PR directly.",
    files: "PRKit/Sources · app/PRHub",
    checklist: [
      { done: false, text: "Search tab & debounced query bar", liveWhen: "search_tab" },
      { done: false, text: "Filter by state (open / merged / closed) & repo", liveWhen: "search_tab" },
      { done: false, text: "Open result directly into PR detail view", liveWhen: "search_tab" }
    ]
  },
  worker: {
    kicker: "EDGE API · CLOUDFLARE WORKER",
    title: "PRHub API Worker",
    summary: "Single edge entry point handling GitHub App OAuth + PKCE sign-in, encrypted user tokens, per-IP/per-user rate limits, and versioned PR/diff/file routes.",
    files: "worker/src/index.ts · hosted.ts · rate-limit.ts",
    checklist: [
      { done: true, text: "GitHub App OAuth PKCE & sealed token keyring" },
      { done: true, text: "Per-token rate-limit reserve guard (rate-limit.ts)" },
      { done: true, text: "Delegated same-account service auth & /device/config" }
    ]
  },
  webhooks: {
    kicker: "GITHUB APP · REAL-TIME INGEST",
    title: "POST /github/webhook",
    summary: "Verifies GitHub HMAC-SHA256 signatures, resolves repository visibility per signed-in member in the Installation DO, and wakes affected PrIndex objects within seconds.",
    files: "worker/src/webhook.ts · installations.ts · installation-core.ts",
    checklist: [
      { done: true, text: "HMAC-SHA256 signature verification" },
      { done: true, text: "Per-installation visibility gating via user tokens" },
      { done: false, text: "Zero-poll D1 search upsert on pull_request events", liveWhen: "search_sync" }
    ]
  },
  do_storage: {
    kicker: "STATEFUL EDGE · SQLITE DO + R2",
    title: "Per-User Durable Objects + R2",
    summary: "Each user has isolated SQLite Durable Objects (PrIndex for open PRs, UserAccount for sealed tokens, AiJobs for async AI) plus R2 DIFFS for immutable versioned diffs and files.",
    files: "worker/src/pr-index.ts · account.ts · versioned.ts",
    checklist: [
      { done: true, text: "Per-user PrIndex SQLite DO with alarm polling" },
      { done: true, text: "R2 immutable versioned diff, file & detail cache" },
      { done: true, text: "Account deletion wipes DO state and R2 prefix" }
    ]
  },
  search_sync: {
    kicker: "INDEX SYNC · RELEASE 1",
    title: "Webhook + Rate-Limited Backfill Sync",
    summary: "Keeps the D1 search index fresh via instant webhook upserts (0 GitHub API calls) and a rate-limit-aware initial backfill per user respecting rate-limit.ts reserves.",
    files: "worker/src/search-index.ts · rate-limit.ts",
    checklist: [
      { done: false, text: "Upsert PR metadata from webhook payloads", liveWhen: "search_sync" },
      { done: false, text: "Upsert open PRs synced by PrIndex passes", liveWhen: "search_sync" },
      { done: false, text: "Rate-limit-guarded historical backfill (POST /prs/search/sync)", liveWhen: "search_sync" }
    ]
  },
  search_d1: {
    kicker: "DATABASE · CLOUDFLARE D1",
    title: "D1 PR Search Index (FTS5)",
    summary: "Cloudflare D1 SQLite database storing per-user scoped PR search rows (repo, number, title, state, author, updated_at) with an FTS5 virtual table for sub-50ms edge search.",
    files: "worker/src/search-index.ts · deploy/hosted/wrangler.jsonc",
    checklist: [
      { done: false, text: "pr_search_items table + FTS5 virtual index", liveWhen: "search_d1" },
      { done: false, text: "Per-user row scoping & cleanup on Delete Account", liveWhen: "search_d1" },
      { done: false, text: "GET /prs/search endpoint with state/repo filters", liveWhen: "search_d1" }
    ]
  },
  ai_chat: {
    kicker: "AI · CONTAINER + JOBS",
    title: "AI PR Chat, Key Lines & Rewrite",
    summary: "Generates key-line review summaries, PR rewrites, and interactive Ask AI answers using AiJobs Durable Objects and sleep-on-idle AgentContainer instances.",
    files: "worker/src/ask.ts · ai-jobs.ts · agent-container.ts",
    checklist: [
      { done: true, text: "Key lines & PR description rewrite pipeline" },
      { done: true, text: "Ask AI with read-only repository checkout" },
      { done: true, text: "Per-user Anthropic key or allowlisted subscription" }
    ]
  },
  push: {
    kicker: "NOTIFICATIONS · APNS",
    title: "APNs Push & Sync Wakes",
    summary: "Delivers silent sync wakes and review-request notifications with 30-minute spacing and working-week SLA gating.",
    files: "worker/src/apns.ts · alerts.ts · push-gate.ts",
    checklist: [
      { done: true, text: "Direct APNs JWT signing & silent sync wakes" },
      { done: true, text: "Review-request, approval & changes-requested alerts" },
      { done: true, text: "Per-device registration & cleanup on sign-out" }
    ]
  },
  feedbackkit: {
    kicker: "IN-APP FEEDBACK",
    title: "FeedbackKit Integration",
    summary: "Connects in-app feedback threads via a same-account Worker service binding and short-lived signed direct tokens.",
    files: "worker/src/feedback-token.ts · config.ts",
    checklist: [
      { done: true, text: "Same-account Cloudflare service binding" },
      { done: true, text: "Short-lived signed token handoff (/feedback/token)" }
    ]
  }
};

let latestStatus = null;
let selectedId = "search_d1";

function stateLabel(state) {
  if (state === "live") return "LIVE";
  if (state === "standby") return "STANDBY";
  return "PLANNED";
}

function stateColors(state) {
  if (state === "live") return { bg: "var(--live-soft)", fg: "var(--live)" };
  if (state === "standby") return { bg: "var(--standby-soft)", fg: "var(--standby)" };
  return { bg: "var(--unbuilt-bg)", fg: "var(--unbuilt)" };
}

function renderInspector(id) {
  selectedId = id;
  const spec = NODES[id];
  if (!spec) return;
  document.querySelectorAll(".node").forEach((n) => n.classList.toggle("is-selected", n.dataset.id === id));
  const state = latestStatus?.components?.[id] ?? "unbuilt";
  document.getElementById("insKicker").textContent = spec.kicker;
  document.getElementById("insTitle").textContent = spec.title;
  document.getElementById("insSummary").textContent = spec.summary;
  const statusEl = document.getElementById("insStatus");
  statusEl.innerHTML = "";
  const pill = document.createElement("span");
  pill.className = "pill " + state;
  pill.textContent = stateLabel(state);
  statusEl.appendChild(pill);
  if (id === "search_d1" && latestStatus?.search?.enabled) {
    statusEl.append(" · " + latestStatus.search.indexed_prs + " PRs across " + latestStatus.search.indexed_repos + " repos");
  }
  document.getElementById("insFiles").innerHTML = spec.files
    .split(" · ")
    .map((f) => "<code>" + f + "</code>")
    .join(" · ");
  const list = document.getElementById("insChecklist");
  list.replaceChildren();
  for (const item of spec.checklist) {
    const isDone = item.liveWhen ? latestStatus?.components?.[item.liveWhen] === "live" : item.done;
    const li = document.createElement("li");
    li.className = isDone ? "done" : "todo";
    const mark = document.createElement("span");
    mark.className = "mark";
    mark.textContent = isDone ? "✓" : "○";
    const text = document.createElement("span");
    text.textContent = item.text;
    li.append(mark, text);
    list.appendChild(li);
  }
}

function applyStatus(data) {
  latestStatus = data;
  const modePill = document.getElementById("modePill");
  modePill.className = "pill live";
  modePill.innerHTML = '<span class="dot"></span>' + (data.mode === "hosted" ? "Hosted Mode" : "Self-Hosted");

  document.getElementById("sbBuilt").textContent = String(data.summary.live + data.summary.standby);
  document.getElementById("sbPlanned").textContent = String(data.summary.planned);
  document.getElementById("sbWebhooks").textContent = data.features.webhooks ? "Active" : "Standby";
  document.getElementById("sbSearch").textContent = data.search.enabled
    ? "Live · " + data.search.indexed_prs + " PRs"
    : "Planned (D1 FTS5)";
  const reserveText = data.rate_limits.reserve_percent + "% (min " + data.rate_limits.reserve_minimum + " req)";
  document.getElementById("sbReserve").textContent = reserveText;
  document.getElementById("decReserve").textContent = reserveText;
  document.getElementById("sbUpdated").textContent =
    "Checked " + new Date(data.now_ms).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit", second: "2-digit" });

  const searchBadge = document.getElementById("searchBadge");
  if (data.search.enabled) {
    searchBadge.className = "pill live";
    searchBadge.textContent = "PR Search · Live (" + data.search.indexed_prs + " PRs)";
  } else {
    searchBadge.className = "pill unbuilt";
    searchBadge.textContent = "PR Search · Planned";
  }

  document.getElementById("mWebhooks").textContent = data.features.webhooks
    ? "Active · HMAC verified"
    : "Standby (poll every " + data.rate_limits.poll_interval_minutes + "m)";
  document.getElementById("mAi").textContent = data.features.ai_chat ? "Active · Ask & Key lines" : "Standby (unconfigured)";
  document.getElementById("mPush").textContent = data.features.push ? "Active · APNs ready" : "Standby (unconfigured)";
  document.getElementById("mFeedback").textContent = data.features.feedbackkit ? "Connected · Direct token" : "Standby (unconfigured)";
  document.getElementById("mSearchTab").textContent = data.search.enabled ? "Live · Instant D1 search" : "Not built yet (Release 1)";
  document.getElementById("mSearchSync").textContent = data.search.enabled ? "Live · Webhook + backfill" : "Not built yet (Release 1)";
  document.getElementById("mSearchD1").textContent = data.search.enabled
    ? data.search.indexed_prs + " PRs · " + data.search.indexed_repos + " repos"
    : "0 PRs indexed · Planned";

  const searchEdgeClass = data.search.enabled ? "edge edge-live" : "edge edge-unbuilt";
  const searchMarker = data.search.enabled ? "url(#arr-live)" : "url(#arr-unbuilt)";
  for (const eid of ["edgeSearchTab", "edgeWebhookSync", "edgeSyncD1"]) {
    const el = document.getElementById(eid);
    el.setAttribute("class", searchEdgeClass);
    el.setAttribute("marker-end", searchMarker);
  }
  for (const lid of ["lblSearchTab", "lblWebhookSync", "lblSyncD1"]) {
    document.getElementById(lid).setAttribute("class", data.search.enabled ? "edge-label" : "edge-label unbuilt");
  }

  for (const [id, state] of Object.entries(data.components)) {
    const node = document.querySelector('.node[data-id="' + id + '"]');
    if (node) {
      node.setAttribute("class", "node state-" + state + (id === selectedId ? " is-selected" : ""));
    }
    const colors = stateColors(state);
    const chipBg = document.querySelector('[data-chip-bg="' + id + '"]');
    const chipTxt = document.querySelector('[data-chip-txt="' + id + '"]');
    if (chipBg) chipBg.setAttribute("fill", colors.bg);
    if (chipTxt) {
      chipTxt.setAttribute("fill", colors.fg);
      chipTxt.textContent = stateLabel(state);
    }
  }
  renderInspector(selectedId);
}

async function refresh() {
  try {
    const res = await fetch("/about/status.json", { cache: "no-store" });
    if (!res.ok) throw new Error("HTTP " + res.status);
    applyStatus(await res.json());
  } catch {
    document.getElementById("sbUpdated").textContent = "Status check failed";
  }
}

document.querySelectorAll(".node").forEach((node) => {
  node.addEventListener("click", () => renderInspector(node.dataset.id));
  node.addEventListener("keydown", (e) => {
    if (e.key === "Enter" || e.key === " ") {
      e.preventDefault();
      renderInspector(node.dataset.id);
    }
  });
});

const SIZE_KEY = "prhub_about_size";
function applySize(size) {
  const valid = size === "large" || size === "huge" ? size : "normal";
  if (valid === "normal") document.documentElement.removeAttribute("data-size");
  else document.documentElement.setAttribute("data-size", valid);
  document.querySelectorAll(".size-btn").forEach((b) => b.setAttribute("aria-pressed", String(b.dataset.size === valid)));
  try { localStorage.setItem(SIZE_KEY, valid); } catch {}
}
document.querySelectorAll(".size-btn").forEach((btn) => btn.addEventListener("click", () => applySize(btn.dataset.size)));
try { applySize(localStorage.getItem(SIZE_KEY) || "normal"); } catch {}

document.getElementById("themeBtn").addEventListener("click", () => {
  const root = document.documentElement;
  const current = root.getAttribute("data-theme");
  const prefersDark = window.matchMedia("(prefers-color-scheme: dark)").matches;
  root.setAttribute("data-theme", current ? (current === "dark" ? "light" : "dark") : (prefersDark ? "light" : "dark"));
});
document.getElementById("refreshBtn").addEventListener("click", refresh);

renderInspector(selectedId);
refresh();
setInterval(refresh, 30000);
</script>
</body>
</html>
`;

export function aboutResponse(): Response {
  return new Response(ABOUT_HTML, {
    headers: {
      "Content-Type": "text/html; charset=utf-8",
      "Cache-Control": "public, max-age=60",
    },
  });
}
