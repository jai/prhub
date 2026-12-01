// Deterministic typography and scaling linter for PRKit and PRHub (DESIGN.md, Typography).
// Blocks text-size escapes, unscaled fonts, off-level styles, non-regular/semibold weights, Dynamic Type clamping,
// unguarded @ScaledMetric on macOS, iPhone-only Font.appleSize leaks, frozen static ChatTheme instances, unset
// AgentChatKit ChatTypography roles, and macOS windows missing `.macTextScaled(...)`.
// Opt out a genuine exception with `// type-check: allow <reason>` on the same line or within two comment lines above.
import { readFileSync, readdirSync, statSync } from "node:fs";
import { dirname, join, relative, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const STYLES = "largeTitle|title|title2|title3|headline|subheadline|body|callout|footnote|caption|caption2";
const OFF_WEIGHTS = "ultraLight|thin|light|medium|bold|heavy|black";

const LINE_RULES = [
  {
    name: "system-style",
    pattern: new RegExp(
      `(\\.font\\(\\s*\\.(${STYLES})\\b)|(\\bFont\\.(${STYLES})\\b)|(\\.font\\s*=\\s*\\.(${STYLES})\\b)|(\\.system\\(\\s*\\.(${STYLES})\\b)`
    ),
    say: "use an AppFont token (.appFootnote, .app(.caption, design: .monospaced)), never a raw system style",
    exempt: [/(^|\/)AppFont\.swift$/, /(^|\/)DesignTokens\.swift$/],
  },
  {
    name: "fixed-size",
    pattern:
      /\.system\(\s*size:|Font\.system\(\s*size:|fixedSize:\s*[0-9a-zA-Z]|\b(?:UI|NS)Font\.(?:systemFont|monospacedSystemFont|monospacedDigitSystemFont)\(|\b(?:UI|NS)Font\(\s*name:/,
    say: "fixed point sizes do not scale with Dynamic Type or MacTextSize: use an AppFont style",
    exempt: [
      /(^|\/)AppFont\.swift$/,
      /(^|\/)DiffFont\.swift$/,
      /(^|\/)DiffStyle\.swift$/,
      /(^|\/)Phone\/DiffTableCells\.swift$/,
      /(^|\/)Mac\/DiffTableCells\+Mac\.swift$/,
    ],
  },
  {
    name: "unscaled-custom-font",
    pattern: /(?:\bFont)?\.custom\(\s*[^,)]+,\s*size:\s*[^,)]+\)/,
    say: "Font.custom(_:size:) without relativeTo: does not scale: use AppFont or pass relativeTo:",
    exempt: [/(^|\/)AppFont\.swift$/],
  },
  {
    name: "off-weight",
    pattern: new RegExp(
      `\\.weight\\([^)]*\\.(${OFF_WEIGHTS})\\b|weight:\\s*\\.(${OFF_WEIGHTS})\\b|\\.fontWeight\\([^)]*\\.(${OFF_WEIGHTS})\\b|\\.bold\\(\\)`
    ),
    say: "DESIGN.md weights are regular and semibold only",
    exempt: [
      /(^|\/)AppFont\.swift$/,
      /(^|\/)DesignTokens\.swift$/,
      /(^|\/)DiffStyle\.swift$/,
      /(^|\/)Phone\/DiffTableCells\.swift$/,
      /(^|\/)Mac\/DiffTableCells\+Mac\.swift$/,
    ],
  },
  {
    name: "off-level",
    pattern:
      /\.app(?:LargeTitle|Title|Title2|Headline|Body|Callout)\b|\.app\(\s*\.(?:largeTitle|title|title2|headline|body|callout)\b|\.appSubheadline\b(?!\.weight\(\s*\.semibold\s*\))|\.appTitle3\b(?!\.weight\(\s*\.semibold\s*\))/,
    say: "use a DESIGN.md Typography level (.appTitle3.weight(.semibold), .appSubheadline.weight(.semibold), .appFootnote, .appCaption, .appCaption2)",
    exempt: [/(^|\/)AppFont\.swift$/, /(^|\/)DesignTokens\.swift$/],
  },
  {
    name: "dynamic-type-cap",
    pattern: /\.dynamicTypeSize\(|\.minimumScaleFactor\(/,
    say: "never clamp Dynamic Type or shrink text below the chosen scale: lay out for large sizes instead",
    exempt: [/(^|\/)AppFont\.swift$/],
  },
  {
    name: "ios-base-size-leak",
    pattern: /\bFont\.appleSize\(/,
    say: "use Font.baseSize(_:) instead of iPhone-only Font.appleSize(_:) so macOS uses x-mac-typography",
    exempt: [/(^|\/)AppFont\.swift$/],
  },
];

const HEADING_FONT =
  /\.(?:appTitle3\.weight\(\s*\.semibold\s*\)|appSubheadline\.weight\(\s*\.semibold\s*\)|appFootnote\.weight\(\s*\.semibold\s*\))|\bPRSectionTitle\(/;

/**
 * Strips single-line and multi-line comments from Swift lines, keeping line count identical.
 * @param {string[]} lines
 * @returns {string[]}
 */
export function stripSwiftComments(lines) {
  let inBlock = false;
  return lines.map((raw) => {
    let out = "";
    let i = 0;
    let inString = false;
    while (i < raw.length) {
      const ch = raw[i];
      const next = raw[i + 1];
      if (inBlock) {
        if (ch === "*" && next === "/") {
          inBlock = false;
          i += 2;
        } else {
          i += 1;
        }
        continue;
      }
      if (!inString && ch === "/" && next === "/") {
        break;
      }
      if (!inString && ch === "/" && next === "*") {
        inBlock = true;
        i += 2;
        continue;
      }
      if (ch === '"') {
        let backslashes = 0;
        for (let k = i - 1; k >= 0 && raw[k] === "\\"; k -= 1) backslashes += 1;
        if (backslashes % 2 === 0) inString = !inString;
      }
      out += ch;
      i += 1;
    }
    return out;
  });
}

function isAllowed(lines, index) {
  if (/type-check:\s*allow\b/.test(lines[index] ?? "")) return true;
  for (let offset = 1; offset <= 2; offset += 1) {
    const prev = lines[index - offset];
    if (prev === undefined) break;
    if (/type-check:\s*allow\b/.test(prev)) return true;
    // Only walk past contiguous comment lines above the target line.
    if (!/^\s*\/\//.test(prev)) break;
  }
  return false;
}

/**
 * Tracks `#if os(...)` preprocessor branches so we know whether a line compiles on macOS.
 * Returns an array of booleans indexed by line number: `true` if macOS is explicitly excluded.
 * @param {string[]} codeLines
 * @param {string} filePath
 * @returns {boolean[]}
 */
export function macExcludedByLine(codeLines, filePath) {
  if (/(^|\/)Phone\//.test(filePath)) {
    return codeLines.map(() => true);
  }
  /** @type {{ cond: string, inElse: boolean }[]} */
  const stack = [];
  return codeLines.map((line) => {
    const trimmed = line.trim();
    const ifMatch = trimmed.match(/^#if\s+(.+)$/);
    if (ifMatch) {
      stack.push({ cond: ifMatch[1].trim(), inElse: false });
      return false;
    }
    if (/^#elseif\s+/.test(trimmed)) {
      const top = stack[stack.length - 1];
      if (top) {
        top.cond = trimmed.replace(/^#elseif\s+/, "").trim();
        top.inElse = false;
      }
      return false;
    }
    if (/^#else\b/.test(trimmed)) {
      const top = stack[stack.length - 1];
      if (top) top.inElse = true;
      return false;
    }
    if (/^#endif\b/.test(trimmed)) {
      stack.pop();
      return false;
    }
    return stack.some(({ cond, inElse }) => {
      if (!inElse && /\bos\(iOS\)/.test(cond) && !/\bos\(macOS\)/.test(cond)) return true;
      if (inElse && /\bos\(macOS\)/.test(cond)) return true;
      return false;
    });
  });
}

/**
 * Runs all per-file typography and scaling rules against one Swift file's source.
 * @param {string} relPath
 * @param {string} content
 * @returns {{ file: string, line: number, rule: string, message: string }[]}
 */
export function checkSource(relPath, content) {
  const normalized = relPath.replaceAll("\\", "/");
  const lines = content.split("\n");
  const codeLines = stripSwiftComments(lines);
  const macExcluded = macExcludedByLine(codeLines, normalized);
  const findings = [];

  for (let i = 0; i < lines.length; i += 1) {
    const code = codeLines[i];
    if (!code.trim() || isAllowed(lines, i)) continue;

    for (const rule of LINE_RULES) {
      if (rule.exempt.some((re) => re.test(normalized))) continue;
      if (rule.pattern.test(code)) {
        findings.push({ file: normalized, line: i + 1, rule: rule.name, message: rule.say });
      }
    }

    if (/@ScaledMetric\b/.test(code) && !macExcluded[i]) {
      findings.push({
        file: normalized,
        line: i + 1,
        rule: "unguarded-scaled-metric",
        message:
          "@ScaledMetric does not scale with MacTextSize on macOS: guard with #if os(macOS) MacTextSize branch",
      });
    }

    if (/\bstatic\s+let\s+\w+\s*(?::\s*ChatTheme\b|=\s*ChatTheme\b)/.test(code) && !macExcluded[i]) {
      findings.push({
        file: normalized,
        line: i + 1,
        rule: "static-chat-theme",
        message: "do not freeze ChatTheme in a static let on macOS: resolve per MacTextSize.scale",
      });
    }

    if (/\.accessibilityAddTraits\(\s*\.isHeader\s*\)/.test(code)) {
      const lookback = codeLines.slice(Math.max(0, i - 20), i + 1).join("\n");
      if (!HEADING_FONT.test(lookback)) {
        findings.push({
          file: normalized,
          line: i + 1,
          rule: "heading-level",
          message:
            "a header (.isHeader) must declare a DESIGN.md heading level (.appTitle3/.appSubheadline/.appFootnote semibold)",
        });
      }
    }
  }

  return findings;
}

/**
 * Verifies `ChatTheme+PRHub.swift` defines all four AgentChatKit `ChatTypography` roles and stays dynamic on macOS.
 * @param {string} relPath
 * @param {string} content
 * @returns {{ file: string, line: number, rule: string, message: string }[]}
 */
export function checkChatTheme(relPath, content) {
  const normalized = relPath.replaceAll("\\", "/");
  const code = stripSwiftComments(content.split("\n")).join("\n");
  const findings = [];

  for (const role of ["meta", "objectTitle", "body", "control"]) {
    if (!new RegExp(`\\b${role}:\\s*ChatTextStyle\\(`).test(code)) {
      findings.push({
        file: normalized,
        line: 1,
        rule: "chat-theme-typography",
        message: `set ChatTypography.${role} to a DESIGN.md level so AgentChatKit never falls back to unscaled kit defaults`,
      });
    }
  }

  if (/\bstatic\s+let\s+prHub\b/.test(code)) {
    findings.push({
      file: normalized,
      line: 1,
      rule: "static-chat-theme",
      message: "ChatTheme.prHub must be a scale-aware static var (not static let) so macOS text size updates live",
    });
  }

  return findings;
}

/**
 * Verifies every macOS top-level window view in `app/PRHub/Mac/*.swift` applies `.macTextScaled(`.
 * @param {string} relPath
 * @param {string} content
 * @returns {{ file: string, line: number, rule: string, message: string }[]}
 */
export function checkMacWindowScaling(relPath, content) {
  const normalized = relPath.replaceAll("\\", "/");
  const lines = content.split("\n");
  const code = stripSwiftComments(lines).join("\n");
  if (!/\bstruct\s+\w+\s*:\s*View\b/.test(code)) return [];
  if (lines.some((line) => /type-check:\s*allow\s+mac-window-text-scaling\b/.test(line))) return [];
  if (!/\.macTextScaled\(/.test(code)) {
    return [
      {
        file: normalized,
        line: 1,
        rule: "mac-window-text-scaling",
        message: "every macOS window root view must apply .macTextScaled(...) so View → Make Text Bigger/Smaller scales it",
      },
    ];
  }
  return [];
}

function swiftFiles(dir) {
  return readdirSync(dir).flatMap((name) => {
    const full = join(dir, name);
    if (statSync(full).isDirectory()) return name === "Debug" ? [] : swiftFiles(full);
    return name.endsWith(".swift") ? [full] : [];
  });
}

/**
 * Runs the typography and scaling check across the chosen scope (`prkit`, `ios`, or `all`).
 * @param {string} repoRoot
 * @param {"prkit" | "ios" | "all"} scope
 */
export function runTypeCheck(repoRoot, scope = "all") {
  const roots = [];
  if (scope === "prkit" || scope === "all") {
    roots.push(
      join(repoRoot, "PRKit/Sources/PRKitDesign"),
      join(repoRoot, "PRKit/Sources/PRKit"),
      join(repoRoot, "PRKit/Sources/FeatureKit")
    );
  }
  if (scope === "ios" || scope === "all") {
    roots.push(join(repoRoot, "app/PRHub"));
  }

  const findings = [];
  for (const file of roots.flatMap(swiftFiles)) {
    const rel = relative(repoRoot, file).replaceAll("\\", "/");
    const content = readFileSync(file, "utf8");
    findings.push(...checkSource(rel, content));
    if (rel === "PRKit/Sources/PRKit/ChatTheme+PRHub.swift") {
      findings.push(...checkChatTheme(rel, content));
    }
    if (/^app\/PRHub\/Mac\/[^/]+\.swift$/.test(rel)) {
      findings.push(...checkMacWindowScaling(rel, content));
    }
  }
  return findings;
}

const isMain = process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (isMain) {
  const here = dirname(fileURLToPath(import.meta.url));
  const repoRoot = join(here, "../../..");
  const scopeFlag = process.argv.indexOf("--scope");
  const scope = scopeFlag >= 0 ? process.argv[scopeFlag + 1] : "all";
  if (!["prkit", "ios", "all"].includes(scope)) {
    console.error(`type-check: invalid --scope '${scope}' (expected prkit, ios, or all)`);
    process.exit(2);
  }
  const findings = runTypeCheck(repoRoot, /** @type {"prkit" | "ios" | "all"} */ (scope));
  if (findings.length > 0) {
    for (const f of findings) {
      console.error(`${f.file}:${f.line}: ${f.rule}: ${f.message}`);
    }
    console.error(`type-check: ${findings.length} typography/scaling violation(s) found (${scope})`);
    process.exit(1);
  }
  console.log(`type-check: clean (${scope})`);
}
