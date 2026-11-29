/**
 * 1-screen 30-second mental model (`GET /about/worldview`), linked from `/about`.
 * Strictly public-safe: hydrates live status from `/about/status.json`.
 */

const WORLDVIEW_HTML = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>PRHub — 30-Second Mental Model</title>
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
    --idle: #9a4a00;
    --idle-soft: rgba(154, 74, 0, 0.11);
    --unbuilt: #7a7368;
    --mono: ui-monospace, "SF Mono", "JetBrains Mono", Menlo, Consolas, monospace;
    --sans: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Segoe UI", sans-serif;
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
      --idle: #f0b35a;
      --idle-soft: rgba(240, 179, 90, 0.14);
      --unbuilt: #8e96a0;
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
    --idle: #f0b35a;
    --idle-soft: rgba(240, 179, 90, 0.14);
    --unbuilt: #8e96a0;
  }
  html { -webkit-text-size-adjust: 100%; text-size-adjust: 100%; }
  :root[data-size="large"] { font-size: 118%; }
  :root[data-size="huge"] { font-size: 136%; }
  * { box-sizing: border-box; }
  body {
    margin: 0;
    font-family: var(--sans);
    font-size: 1.125rem;
    line-height: 1.6;
    color: var(--text);
    background-color: var(--bg);
    -webkit-font-smoothing: antialiased;
  }
  p, li { max-width: 68ch; }
  a:focus-visible, button:focus-visible { outline: 3px solid var(--accent); outline-offset: 3px; }
  .page {
    max-width: 72rem;
    margin: 0 auto;
    padding: 1.2rem max(1.1rem, env(safe-area-inset-right, 0px)) 2rem max(1.1rem, env(safe-area-inset-left, 0px));
    min-height: 100vh;
    display: flex;
    flex-direction: column;
    gap: 1rem;
  }
  header {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    justify-content: space-between;
    gap: 0.85rem;
    padding-bottom: 0.85rem;
    border-bottom: 1px solid var(--border);
  }
  .title-wrap { display: flex; align-items: baseline; gap: 0.75rem; flex-wrap: wrap; }
  h1 { margin: 0; font-size: 1.55rem; font-weight: 650; line-height: 1.25; }
  .tag {
    font-size: 0.9rem;
    font-weight: 600;
    padding: 0.2rem 0.6rem;
    border-radius: 6px;
    border: 1px solid var(--accent);
    color: var(--accent);
    background: var(--accent-soft);
  }
  .nav { display: flex; gap: 0.5rem; align-items: center; flex-wrap: wrap; }
  .size-group {
    display: inline-flex;
    border: 1px solid var(--border-strong);
    border-radius: 8px;
    overflow: hidden;
    background: var(--surface);
  }
  .size-group button.btn { border: none; border-right: 1px solid var(--border); border-radius: 0; padding: 0.45rem 0.7rem; }
  .size-group button.btn:last-child { border-right: none; }
  a.btn, button.btn {
    font-family: var(--sans);
    font-size: 0.95rem;
    font-weight: 500;
    min-height: 2.75rem;
    padding: 0.45rem 0.9rem;
    border-radius: 8px;
    border: 1px solid var(--border-strong);
    background: var(--surface);
    color: var(--text);
    text-decoration: none;
    cursor: pointer;
    display: inline-flex;
    align-items: center;
  }
  a.btn:hover, button.btn:hover { border-color: var(--accent); color: var(--accent); }
  a.btn.primary, button.btn[aria-pressed="true"] {
    border-color: var(--accent);
    background: var(--accent-soft);
    color: var(--accent);
    font-weight: 650;
  }

  .band {
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: 10px;
    padding: 1rem 1.2rem;
  }
  .band-head {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    justify-content: space-between;
    gap: 0.5rem;
    margin-bottom: 0.75rem;
  }
  .band-label {
    font-size: 1rem;
    font-weight: 650;
    display: flex;
    align-items: center;
    gap: 0.55rem;
  }
  .step-num {
    display: inline-flex;
    align-items: center;
    justify-content: center;
    width: 1.6rem;
    height: 1.6rem;
    border-radius: 6px;
    background: var(--accent-soft);
    color: var(--accent);
    font-weight: 700;
    font-size: 0.95rem;
  }
  .band-note { font-size: 0.95rem; color: var(--text-dim); }

  .spine-wrap { overflow-x: auto; }
  svg.spine { display: block; width: 100%; min-width: 700px; height: auto; }
  .sp-box { fill: var(--surface-2); stroke: var(--border-strong); stroke-width: 1.8; rx: 7; }
  .sp-box.live { stroke: var(--live); fill: var(--live-soft); }
  .sp-box.standby { stroke: var(--idle); fill: var(--idle-soft); }
  .sp-box.unbuilt { stroke: var(--unbuilt); stroke-dasharray: 4 3; fill: var(--surface); }
  .sp-title { font-family: var(--sans); font-size: 13.5px; font-weight: 700; fill: var(--text); }
  .sp-sub { font-family: var(--sans); font-size: 11px; fill: var(--text-dim); }
  .sp-arrow { stroke: var(--border-strong); stroke-width: 2; fill: none; }
  .sp-arrow.hot { stroke: var(--accent); }
  .sp-arrow.dim { stroke: var(--unbuilt); stroke-dasharray: 4 3; }

  .laws { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 0.85rem; }
  @media (max-width: 860px) { .laws { grid-template-columns: 1fr; } }
  .law {
    border: 1px solid var(--border);
    border-radius: 8px;
    padding: 0.95rem 1.05rem;
    background: var(--surface);
    display: flex;
    flex-direction: column;
    gap: 0.5rem;
  }
  .law-top { display: flex; align-items: baseline; gap: 0.55rem; }
  .law-idx {
    font-size: 0.88rem;
    font-weight: 700;
    color: var(--accent);
    background: var(--accent-soft);
    padding: 0.12rem 0.5rem;
    border-radius: 5px;
    flex-shrink: 0;
  }
  .law h2 { margin: 0; font-size: 1.12rem; font-weight: 650; line-height: 1.3; }
  .mech {
    font-family: var(--mono);
    font-size: 0.88rem;
    background: var(--surface-2);
    border-radius: 6px;
    padding: 0.5rem 0.7rem;
    overflow-x: auto;
    white-space: nowrap;
  }
  .law p { margin: 0; font-size: 0.98rem; color: var(--text-dim); }
  .law code { font-family: var(--mono); font-size: 0.9em; background: var(--surface-2); padding: 0.08rem 0.35rem; border-radius: 4px; color: var(--text); }

  .stack { display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 0.85rem; }
  @media (max-width: 920px) { .stack { grid-template-columns: 1fr; } }
  .col { border: 1px solid var(--border); border-radius: 8px; padding: 0.9rem 1rem; }
  .col.active { border-color: var(--accent); background: var(--accent-soft); }
  .col-title { font-size: 0.95rem; font-weight: 650; color: var(--text-dim); margin: 0 0 0.5rem; display: flex; justify-content: space-between; }
  .col.active .col-title { color: var(--accent); }
  .chips { display: flex; flex-wrap: wrap; gap: 0.45rem; }
  .chip { font-size: 0.9rem; font-weight: 600; padding: 0.2rem 0.58rem; border-radius: 6px; border: 1px solid var(--border); background: var(--surface-2); }
  .chip.done { border-color: var(--live); color: var(--live); background: var(--live-soft); }
  .chip.planned { border-style: dashed; border-color: var(--unbuilt); color: var(--unbuilt); background: var(--surface); }
  .col p { margin: 0; font-size: 0.98rem; }

  footer {
    margin-top: auto;
    display: flex;
    flex-wrap: wrap;
    justify-content: space-between;
    gap: 0.6rem;
    font-size: 0.92rem;
    color: var(--text-dim);
    padding-top: 0.4rem;
  }
</style>
</head>
<body>
<main class="page">
  <header>
    <div class="title-wrap">
      <h1>PRHub — 30-Second Mental Model</h1>
      <span class="tag">Architecture Snapshot</span>
    </div>
    <nav class="nav">
      <a class="btn primary" href="/about">← Live Architecture Map</a>
      <a class="btn" href="/about/status.json">status.json</a>
      <div class="size-group" role="group" aria-label="Text size">
        <button class="btn size-btn" data-size="normal" aria-pressed="true" type="button">A</button>
        <button class="btn size-btn" data-size="large" aria-pressed="false" type="button">A+</button>
        <button class="btn size-btn" data-size="huge" aria-pressed="false" type="button">A++</button>
      </div>
      <button class="btn" id="themeBtn" type="button">Theme</button>
    </nav>
  </header>

  <section class="band" aria-label="Spatial spine">
    <div class="band-head">
      <div class="band-label"><span class="step-num">1</span>What Is Here · Spatial Spine</div>
      <span class="band-note" id="liveSummary">Syncing live status…</span>
    </div>
    <div class="spine-wrap">
      <svg class="spine" viewBox="0 0 1120 116" xmlns="http://www.w3.org/2000/svg" role="img" aria-label="PRHub five-node spatial spine">
        <defs>
          <marker id="a-hot" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="6" markerHeight="6" orient="auto">
            <path d="M 0 1.5 L 8.5 5 L 0 8.5 z" fill="var(--accent)"/>
          </marker>
          <marker id="a-dim" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="6" markerHeight="6" orient="auto">
            <path d="M 0 1.5 L 8.5 5 L 0 8.5 z" fill="var(--unbuilt)"/>
          </marker>
        </defs>

        <rect class="sp-box live" x="6" y="26" width="184" height="64"/>
        <text class="sp-title" x="18" y="50">iOS &amp; macOS App</text>
        <text class="sp-sub" id="spApps" x="18" y="68">PRKit · Offline cache</text>

        <path class="sp-arrow hot" d="M 190 58 L 228 58" marker-end="url(#a-hot)"/>

        <rect class="sp-box live" x="232" y="26" width="194" height="64"/>
        <text class="sp-title" x="244" y="50">PRHub Worker</text>
        <text class="sp-sub" id="spWorker" x="244" y="68">OAuth PKCE · Rate guard</text>

        <path class="sp-arrow hot" d="M 426 44 L 468 28" marker-end="url(#a-hot)"/>
        <path class="sp-arrow dim" id="spSearchEdge" d="M 426 72 L 468 86" marker-end="url(#a-dim)"/>

        <rect class="sp-box live" x="472" y="4" width="204" height="48"/>
        <text class="sp-title" x="484" y="24">PrIndex DO + R2</text>
        <text class="sp-sub" x="484" y="40">Open PRs · Versioned diffs</text>

        <rect class="sp-box unbuilt" id="spSearchBox" x="472" y="62" width="204" height="48"/>
        <text class="sp-title" x="484" y="82">D1 Search (FTS5)</text>
        <text class="sp-sub" id="spSearch" x="484" y="98">Planned · Release 1</text>

        <path class="sp-arrow hot" d="M 676 28 L 716 28" marker-end="url(#a-hot)"/>

        <rect class="sp-box live" id="spWebhooksBox" x="720" y="4" width="186" height="48"/>
        <text class="sp-title" x="732" y="24">GitHub Webhooks</text>
        <text class="sp-sub" id="spWebhooks" x="732" y="40">HMAC · Instant sync</text>

        <path class="sp-arrow hot" d="M 906 28 L 940 28" marker-end="url(#a-hot)"/>

        <rect class="sp-box live" id="spAiBox" x="944" y="4" width="170" height="48"/>
        <text class="sp-title" x="956" y="24">AI &amp; Push</text>
        <text class="sp-sub" id="spAi" x="956" y="40">Ask · Key lines · APNs</text>
      </svg>
    </div>
  </section>

  <section class="band" aria-label="Core architecture laws">
    <div class="band-head">
      <div class="band-label"><span class="step-num">2</span>How PRHub Works · 4 Laws</div>
    </div>
    <div class="laws">
      <article class="law">
        <div class="law-top"><span class="law-idx">LAW 1</span><h2>Each person's token gates visibility and quota</h2></div>
        <div class="mech">User OAuth Token (5,000 req/hr) → rate-limit.ts reserve → Installation DO check</div>
        <p>Background sync pauses automatically when remaining GitHub quota drops below the reserve floor, protecting interactive usage while guaranteeing users only see repos their own token can read.</p>
      </article>

      <article class="law">
        <div class="law-top"><span class="law-idx">LAW 2</span><h2>Webhooks drive freshness; polling only backfills</h2></div>
        <div class="mech">GitHub → POST /github/webhook → Installation DO → PrIndex + D1 Search</div>
        <p>Signed webhook deliveries wake affected users in seconds and upsert PR search metadata directly without burning GitHub API quota.</p>
      </article>

      <article class="law">
        <div class="law-top"><span class="law-idx">LAW 3</span><h2>D1 FTS5 stays on-edge with zero marginal DB cost</h2></div>
        <div class="mech">Workers Paid Plan → DO (open queue) + R2 (diffs) + D1 FTS5 (search)</div>
        <p>Cloudflare D1 ships inside the existing Workers plan with native SQLite FTS5, avoiding external database monthly fees and cross-cloud latency.</p>
      </article>

      <article class="law">
        <div class="law-top"><span class="law-idx">LAW 4</span><h2>Offline-first native clients read versioned snapshots</h2></div>
        <div class="mech">App → /prs &amp; /prs/search → immutable R2 diff/detail versions</div>
        <p>PRKit caches lists, details, and diffs locally on iOS and macOS so opening or switching PRs is instant even on flaky networks.</p>
      </article>
    </div>
  </section>

  <section class="band" aria-label="Release status">
    <div class="band-head">
      <div class="band-label"><span class="step-num">3</span>Built vs Planned</div>
    </div>
    <div class="stack">
      <div class="col">
        <p class="col-title"><span>Live Core</span><span>✓</span></p>
        <div class="chips">
          <span class="chip done">iOS &amp; macOS App</span>
          <span class="chip done">Hosted Worker</span>
          <span class="chip done">GitHub Webhooks</span>
          <span class="chip done">PrIndex DO + R2</span>
          <span class="chip done">AI Chat &amp; Key Lines</span>
          <span class="chip done">FeedbackKit</span>
        </div>
      </div>

      <div class="col active">
        <p class="col-title"><span>Release 1 In Progress</span><span id="relState">Planned</span></p>
        <div class="chips" id="relChips">
          <span class="chip planned">D1 FTS5 Index</span>
          <span class="chip planned">Webhook + Backfill Sync</span>
          <span class="chip planned">iOS &amp; macOS Search Tab</span>
        </div>
      </div>

      <div class="col">
        <p class="col-title"><span>Live Verification</span><span>Edge</span></p>
        <p>Open the <strong>Live Architecture Map</strong> to click every component and watch Search nodes turn green once Release 1 deploys.</p>
      </div>
    </div>
  </section>

  <footer>
    <span>Public-safe mental model snapshot hydrated from <code>/about/status.json</code>.</span>
    <span><a href="/about">Open Live Architecture Map</a></span>
  </footer>
</main>

<script>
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

async function hydrate() {
  try {
    const res = await fetch("/about/status.json", { cache: "no-store" });
    if (!res.ok) return;
    const d = await res.json();
    document.getElementById("spWorker").textContent = (d.mode === "hosted" ? "Hosted" : "Self-hosted") + " · " + d.rate_limits.reserve_percent + "% reserve";
    document.getElementById("spWebhooksBox").setAttribute("class", "sp-box " + d.components.webhooks);
    document.getElementById("spWebhooks").textContent = d.features.webhooks ? "Active · HMAC verified" : "Standby · Polling";
    document.getElementById("spAiBox").setAttribute("class", "sp-box " + d.components.ai_chat);
    document.getElementById("spAi").textContent = d.features.ai_chat ? "Ask · Key lines live" : "Standby";
    document.getElementById("spSearchBox").setAttribute("class", "sp-box " + d.components.search_d1);
    document.getElementById("spSearchEdge").setAttribute("class", "sp-arrow " + (d.search.enabled ? "hot" : "dim"));
    document.getElementById("spSearchEdge").setAttribute("marker-end", d.search.enabled ? "url(#a-hot)" : "url(#a-dim)");
    document.getElementById("spSearch").textContent = d.search.enabled
      ? d.search.indexed_prs + " PRs · " + d.search.indexed_repos + " repos"
      : "Planned · Release 1";
    document.getElementById("relState").textContent = d.search.enabled ? "Live" : "Planned";
    if (d.search.enabled) {
      document.querySelectorAll("#relChips .chip").forEach((c) => { c.className = "chip done"; });
    }
    document.getElementById("liveSummary").textContent =
      "Live: " + d.summary.live + " built · " + d.summary.planned + " planned · Search " + (d.search.enabled ? ("live (" + d.search.indexed_prs + " PRs)") : "planned");
  } catch {
    document.getElementById("liveSummary").textContent = "Offline snapshot";
  }
}
hydrate();
</script>
</body>
</html>
`;

export function worldviewResponse(): Response {
  return new Response(WORLDVIEW_HTML, {
    headers: {
      "Content-Type": "text/html; charset=utf-8",
      "Cache-Control": "public, max-age=60",
    },
  });
}
