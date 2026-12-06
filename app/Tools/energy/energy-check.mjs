// Static SwiftUI energy and CPU linter for PRKit and PRHub.
// Blocks four common battery and frame-rate traps:
//   1. relative-or-timer-text: Text(..., style: .relative/.timer) redraws at 1 Hz (use a minute-granularity helper).
//   2. raw-timeline-view: TimelineView(.everyMinute/.periodic) ticks while hidden/away (use a visibility-gated helper).
//   3. timer-in-swiftui-view: Timer.publish / Timer.scheduledTimer inside SwiftUI views (use structured Task loops).
//   4. main-actor-sync-disk-io: Data(contentsOf:) / .write(to:) inside @MainActor types/views (move off the main actor).
// Opt out a justified exception with `// energy-check: allow <reason>` or `// energy-check: allow <rule>: <reason>`
// on the same line or within two contiguous comment lines above, or add an explicit entry to ALLOWLIST with a reason.
import { readFileSync, readdirSync, statSync } from "node:fs";
import { dirname, join, relative, resolve } from "node:path";
import { fileURLToPath } from "node:url";

/**
 * Explicit file-level allowlist for justified helper implementations, keyed by rule name.
 * Each entry requires both `pattern` (RegExp matching repo-relative POSIX path) and a non-empty `reason`.
 * @type {Record<string, { pattern: RegExp, reason: string }[]>}
 */
export const ALLOWLIST = {
  "relative-or-timer-text": [],
  "raw-timeline-view": [],
  "timer-in-swiftui-view": [],
  "main-actor-sync-disk-io": [],
};

const MODIFIER_WORDS = new Set([
  "public",
  "private",
  "fileprivate",
  "internal",
  "open",
  "package",
  "final",
  "indirect",
  "static",
  "class",
  "override",
  "mutating",
  "nonmutating",
  "convenience",
  "required",
  "nonisolated",
  "isolated",
  "sending",
  "consuming",
  "borrowing",
  "lazy",
  "weak",
  "unowned",
  "optional",
  "dynamic",
  "prefix",
  "postfix",
  "infix",
  "distributed",
  "async",
]);

/**
 * Replaces Swift comments and string literal contents with spaces while preserving line count and exact offsets.
 * Handles nested block comments, raw strings (`#"..."#`), and multiline strings (`"""`).
 * @param {string} source
 * @returns {string}
 */
export function stripSwiftCommentsAndStrings(source) {
  const out = [];
  let i = 0;
  const n = source.length;
  let blockDepth = 0;

  while (i < n) {
    const ch = source[i];
    const next = source[i + 1];

    if (blockDepth > 0) {
      if (ch === "/" && next === "*") {
        blockDepth += 1;
        out.push(" ", " ");
        i += 2;
      } else if (ch === "*" && next === "/") {
        blockDepth -= 1;
        out.push(" ", " ");
        i += 2;
      } else {
        out.push(ch === "\n" ? "\n" : " ");
        i += 1;
      }
      continue;
    }

    if (ch === "/" && next === "/") {
      while (i < n && source[i] !== "\n") {
        out.push(" ");
        i += 1;
      }
      continue;
    }

    if (ch === "/" && next === "*") {
      blockDepth = 1;
      out.push(" ", " ");
      i += 2;
      continue;
    }

    // String literals: optional leading `#` count for raw strings, then `"""` or `"`.
    if (ch === "#" || ch === '"') {
      let hashes = 0;
      let j = i;
      while (j < n && source[j] === "#") {
        hashes += 1;
        j += 1;
      }
      if (source[j] === '"') {
        const isMultiline = source[j + 1] === '"' && source[j + 2] === '"';
        const delimLen = isMultiline ? 3 : 1;
        // Replace opening delimiter with spaces.
        for (let k = i; k < j + delimLen; k += 1) out.push(" ");
        i = j + delimLen;
        while (i < n) {
          const cur = source[i];
          if (cur === "\n") {
            out.push("\n");
            i += 1;
            continue;
          }
          // Backslash escape in non-raw (or matching-hash raw) strings.
          if (cur === "\\") {
            let escHashes = 0;
            while (escHashes < hashes && source[i + 1 + escHashes] === "#") {
              escHashes += 1;
            }
            if (escHashes === hashes && i + 1 + escHashes < n) {
              for (let k = 0; k <= escHashes + 1; k += 1) {
                out.push(source[i + k] === "\n" ? "\n" : " ");
              }
              i += escHashes + 2;
              continue;
            }
          }
          if (cur === '"') {
            let closeOk = true;
            for (let q = 0; q < delimLen; q += 1) {
              if (source[i + q] !== '"') {
                closeOk = false;
                break;
              }
            }
            if (closeOk) {
              for (let h = 0; h < hashes; h += 1) {
                if (source[i + delimLen + h] !== "#") {
                  closeOk = false;
                  break;
                }
              }
            }
            if (closeOk) {
              for (let k = 0; k < delimLen + hashes; k += 1) out.push(" ");
              i += delimLen + hashes;
              break;
            }
          }
          out.push(" ");
          i += 1;
        }
        continue;
      }
    }

    out.push(ch);
    i += 1;
  }

  return out.join("");
}

/**
 * Builds line start offsets for fast index -> 1-based line number lookup.
 * @param {string} text
 * @returns {number[]}
 */
function buildLineStarts(text) {
  const starts = [0];
  for (let i = 0; i < text.length; i += 1) {
    if (text[i] === "\n") starts.push(i + 1);
  }
  return starts;
}

/**
 * Converts a 0-based character offset to a 1-based line number.
 * @param {number[]} lineStarts
 * @param {number} offset
 * @returns {number}
 */
function lineNumberAt(lineStarts, offset) {
  let low = 0;
  let high = lineStarts.length - 1;
  while (low <= high) {
    const mid = (low + high) >> 1;
    if (lineStarts[mid] <= offset) {
      low = mid + 1;
    } else {
      high = mid - 1;
    }
  }
  return Math.max(1, high + 1);
}

/**
 * Checks whether a comment line contains a justified inline `energy-check: allow` directive for `rule`.
 * Requires a non-empty justification reason (a bare `// energy-check: allow` is rejected).
 * @param {string} line
 * @param {string} rule
 * @returns {boolean}
 */
function matchesAllowComment(line, rule) {
  const match = line.match(/\/\/[^\n]*\benergy-check:\s*allow\s+(.+)$/);
  if (!match) return false;
  const rest = match[1].trim();
  if (!rest) return false;

  // Rule-scoped form: `// energy-check: allow <rule>: <reason>` or `// energy-check: allow <rule> - <reason>`
  const scoped = rest.match(/^([a-z][a-z0-9-]+)\s*(?::|-)\s*(.+)$/);
  if (scoped) {
    const [, targetRule, reason] = scoped;
    return targetRule === rule && reason.trim().length >= 3;
  }

  // Reject a bare rule name with no reason (e.g. `// energy-check: allow raw-timeline-view`).
  if (/^(?:relative-or-timer-text|raw-timeline-view|timer-in-swiftui-view|main-actor-sync-disk-io)$/.test(rest)) {
    return false;
  }

  // General form: `// energy-check: allow <reason>`
  return rest.length >= 3;
}

/**
 * Checks whether `lineNumber` (1-based) or up to two contiguous comment lines above it justify opting out of `rule`.
 * @param {string[]} rawLines
 * @param {number} lineNumber
 * @param {string} rule
 * @returns {boolean}
 */
function isInlineAllowed(rawLines, lineNumber, rule) {
  const index = lineNumber - 1;
  if (matchesAllowComment(rawLines[index] ?? "", rule)) return true;
  for (let offset = 1; offset <= 2; offset += 1) {
    const prev = rawLines[index - offset];
    if (prev === undefined) break;
    if (matchesAllowComment(prev, rule)) return true;
    if (!/^\s*\/\//.test(prev)) break;
  }
  return false;
}

/**
 * Checks whether `relPath` is explicitly allowlisted for `rule` with a non-empty reason.
 * @param {string} relPath
 * @param {string} rule
 * @param {Record<string, { pattern: RegExp, reason: string }[]>} allowlist
 * @returns {boolean}
 */
function isFileAllowed(relPath, rule, allowlist) {
  const entries = allowlist[rule] ?? [];
  return entries.some((entry) => entry.reason.trim().length > 0 && entry.pattern.test(relPath));
}

/**
 * Finds the matching closing parenthesis index for `openIndex` (`text[openIndex] === "("`), or -1 if unmatched.
 * @param {string} text
 * @param {number} openIndex
 * @returns {number}
 */
function findMatchingParen(text, openIndex) {
  let depth = 0;
  for (let i = openIndex; i < text.length; i += 1) {
    const ch = text[i];
    if (ch === "(") depth += 1;
    else if (ch === ")") {
      depth -= 1;
      if (depth === 0) return i;
    }
  }
  return -1;
}

/**
 * Strips balanced `<...>` generic parameter clauses from a declaration header so `struct Foo<T: View>`
 * is not misclassified as conforming to `View`.
 * @param {string} text
 * @returns {string}
 */
function stripAngleBrackets(text) {
  let out = "";
  let depth = 0;
  for (let i = 0; i < text.length; i += 1) {
    const ch = text[i];
    if (ch === "<") {
      depth += 1;
      out += " ";
    } else if (ch === ">" && depth > 0) {
      depth -= 1;
      out += " ";
    } else if (depth === 0) {
      out += ch;
    } else {
      out += " ";
    }
  }
  return out;
}

/**
 * Extracts only the modifier/attribute prefix immediately preceding a declaration keyword inside a header segment.
 * Prevents attributes from an unrelated earlier statement from bleeding into a subsequent declaration.
 * @param {string} prefix
 * @returns {string}
 */
function extractDeclarationModifiers(prefix) {
  let i = prefix.length;

  const skipWhitespace = () => {
    while (i > 0 && /\s/.test(prefix[i - 1])) i -= 1;
  };

  while (i > 0) {
    skipWhitespace();
    if (i === 0) break;

    // Attribute with arguments: `@Available(...)` / `@MainActor` / `nonisolated(unsafe)`
    if (prefix[i - 1] === ")") {
      let depth = 0;
      let j = i - 1;
      while (j >= 0) {
        if (prefix[j] === ")") depth += 1;
        else if (prefix[j] === "(") {
          depth -= 1;
          if (depth === 0) break;
        }
        j -= 1;
      }
      if (depth !== 0) break;
      let wordEnd = j;
      while (wordEnd > 0 && /\s/.test(prefix[wordEnd - 1])) wordEnd -= 1;
      let wordStart = wordEnd;
      while (wordStart > 0 && /[A-Za-z0-9_@.]/.test(prefix[wordStart - 1])) wordStart -= 1;
      const head = prefix.slice(wordStart, wordEnd);
      if (head.startsWith("@") || head === "nonisolated" || head === "private" || head === "fileprivate" || head === "internal") {
        i = wordStart;
        continue;
      }
      break;
    }

    let wordStart = i;
    while (wordStart > 0 && /[A-Za-z0-9_@.]/.test(prefix[wordStart - 1])) wordStart -= 1;
    const token = prefix.slice(wordStart, i);
    if (!token) break;
    if (token.startsWith("@") || MODIFIER_WORDS.has(token)) {
      i = wordStart;
      continue;
    }
    break;
  }

  return prefix.slice(i);
}

/**
 * Parses a header preceding `{` to identify whether it opens a type, extension, member, or closure,
 * and computes its SwiftUI `View` and `@MainActor` isolation state.
 * @param {string} header
 * @param {{ isView: boolean, isMainActor: boolean }} parent
 * @param {Set<string>} fileViewTypes
 * @param {Set<string>} fileMainActorTypes
 * @param {string} bodyAfterOpenBrace
 * @returns {{ isView: boolean, isMainActor: boolean, declaredType?: { name: string, isView: boolean, isMainActor: boolean } }}
 */
function classifyScope(header, parent, fileViewTypes, fileMainActorTypes, bodyAfterOpenBrace) {
  const trimmed = header.trim();

  // Check for type or extension declaration near the end of the header.
  const declRegex = /\b(struct|class|enum|actor|extension|protocol)\s+([A-Za-z_][A-Za-z0-9_.]*)\b/g;
  let lastTypeMatch = null;
  for (const m of trimmed.matchAll(declRegex)) {
    lastTypeMatch = m;
  }

  if (lastTypeMatch) {
    const keyword = lastTypeMatch[1];
    const typeName = lastTypeMatch[2];
    const afterKeyword = trimmed.slice(lastTypeMatch.index + lastTypeMatch[0].length);
    // Ensure this type keyword actually owns the opening `{` (no `=` assignment or function body after it).
    if (!/[=]/.test(afterKeyword) && !/\bfunc\b/.test(afterKeyword)) {
      const modifiers = extractDeclarationModifiers(trimmed.slice(0, lastTypeMatch.index));
      const hasMainActorAttr = /@MainActor\b/.test(modifiers);
      const cleanTail = stripAngleBrackets(afterKeyword).replace(/\bwhere\b[\s\S]*$/, "");
      const colonIdx = cleanTail.indexOf(":");
      const conformances = colonIdx >= 0 ? cleanTail.slice(colonIdx + 1) : "";
      const conformsToView = /\b(?:SwiftUI\.)?(?:View|ViewModifier)\b/.test(conformances);

      if (keyword === "extension") {
        const shortName = typeName.split(".").pop() ?? typeName;
        const isView =
          typeName === "View" ||
          typeName === "SwiftUI.View" ||
          typeName === "ViewModifier" ||
          typeName === "SwiftUI.ViewModifier" ||
          conformsToView ||
          fileViewTypes.has(shortName);
        const isMainActor = hasMainActorAttr || isView || fileMainActorTypes.has(shortName);
        return { isView, isMainActor };
      }

      if (keyword === "actor") {
        return {
          isView: false,
          isMainActor: false,
          declaredType: { name: typeName, isView: false, isMainActor: false },
        };
      }

      const isView = conformsToView;
      const isMainActor = hasMainActorAttr || isView;
      return {
        isView,
        isMainActor,
        declaredType: { name: typeName, isView, isMainActor },
      };
    }
  }

  // Check for function, init, subscript, or computed property declaration.
  const memberRegex = /\b(func|init|subscript|var)\b/g;
  let lastMemberMatch = null;
  for (const m of trimmed.matchAll(memberRegex)) {
    lastMemberMatch = m;
  }
  if (lastMemberMatch) {
    const afterMember = trimmed.slice(lastMemberMatch.index + lastMemberMatch[0].length);
    // Distinguish a member body (`func foo() {` / `var x: Int {`) from a closure call inside a statement (`var x = Task.detached {`).
    const hasEqualsBeforeBrace = /(?:^|[^=!<>])=(?![=>])/.test(afterMember);
    if (!hasEqualsBeforeBrace) {
      const modifiers = extractDeclarationModifiers(trimmed.slice(0, lastMemberMatch.index));
      const isNonisolated = /\bnonisolated\b(?!\s*\(\s*unsafe\s*\))/.test(modifiers);
      const hasMainActorAttr = /@MainActor\b/.test(modifiers);
      const isViewBuilderMember =
        /@ViewBuilder\b/.test(modifiers) ||
        /(?::|->)\s*some\s+(?:SwiftUI\.)?View\b/.test(afterMember);
      return {
        isView: parent.isView || isViewBuilderMember,
        isMainActor: isNonisolated ? false : hasMainActorAttr || isViewBuilderMember ? true : parent.isMainActor,
      };
    }
  }

  // Otherwise this `{` opens a control-flow block or closure.
  const closureIntro = bodyAfterOpenBrace.slice(0, 120);
  const closureHasMainActor = /^\s*(?:\[[^\]]*\]\s*)?@MainActor\b/.test(closureIntro) || /^\s*@MainActor\b/.test(closureIntro);
  if (closureHasMainActor || /\bMainActor\.run\s*(?:\([^)]*\))?\s*$/.test(trimmed)) {
    return { isView: parent.isView, isMainActor: true };
  }

  // Check if the expression immediately preceding `{` detaches from the main actor.
  const tailLines = trimmed.split("\n").slice(-3).join(" ");
  if (/\bTask\.detached\b(?:\s*\([^)]*\))?\s*$/.test(tailLines)) {
    return { isView: parent.isView, isMainActor: false };
  }
  if (/\bDispatchQueue\.global\s*\([^)]*\)\s*\.(?:async|sync)\b(?:\s*\([^)]*\))?\s*$/.test(tailLines)) {
    return { isView: parent.isView, isMainActor: false };
  }

  return { isView: parent.isView, isMainActor: parent.isMainActor };
}

/**
 * Pre-scans a stripped Swift file for top-level / nested type declarations that conform to View or carry @MainActor,
 * so extensions in the same file (or across files in a module) inherit the type's isolation and View status.
 * @param {string} stripped
 * @param {Set<string>} [seedViewTypes]
 * @param {Set<string>} [seedMainActorTypes]
 * @returns {{ fileViewTypes: Set<string>, fileMainActorTypes: Set<string> }}
 */
export function collectFileTypes(stripped, seedViewTypes = new Set(), seedMainActorTypes = new Set()) {
  const fileViewTypes = new Set(seedViewTypes);
  const fileMainActorTypes = new Set(seedMainActorTypes);
  const stack = [{ isView: false, isMainActor: false }];
  let header = "";

  for (let i = 0; i < stripped.length; i += 1) {
    const ch = stripped[i];
    if (ch === "{") {
      const parent = stack[stack.length - 1];
      const next = classifyScope(header, parent, fileViewTypes, fileMainActorTypes, stripped.slice(i + 1, i + 121));
      if (next.declaredType) {
        if (next.declaredType.isView) fileViewTypes.add(next.declaredType.name);
        if (next.declaredType.isMainActor) fileMainActorTypes.add(next.declaredType.name);
      }
      stack.push({ isView: next.isView, isMainActor: next.isMainActor });
      header = "";
    } else if (ch === "}") {
      if (stack.length > 1) stack.pop();
      header = "";
    } else if (ch === ";") {
      header = "";
    } else {
      header += ch;
    }
  }

  return { fileViewTypes, fileMainActorTypes };
}

/**
 * Computes the active `{ isView, isMainActor }` scope at every character offset in `stripped`.
 * Returns an array of sorted spans `{ start, end, isView, isMainActor }`.
 * @param {string} stripped
 * @param {Set<string>} [knownViewTypes]
 * @param {Set<string>} [knownMainActorTypes]
 * @returns {{ start: number, end: number, isView: boolean, isMainActor: boolean }[]}
 */
function buildScopeSpans(stripped, knownViewTypes = new Set(), knownMainActorTypes = new Set()) {
  const { fileViewTypes, fileMainActorTypes } = collectFileTypes(stripped, knownViewTypes, knownMainActorTypes);
  const stack = [{ isView: false, isMainActor: false }];
  /** @type {{ start: number, end: number, isView: boolean, isMainActor: boolean }[]} */
  const spans = [];
  let spanStart = 0;
  let header = "";

  for (let i = 0; i < stripped.length; i += 1) {
    const ch = stripped[i];
    if (ch === "{") {
      const cur = stack[stack.length - 1];
      if (i > spanStart) {
        spans.push({ start: spanStart, end: i, isView: cur.isView, isMainActor: cur.isMainActor });
      }
      const next = classifyScope(header, cur, fileViewTypes, fileMainActorTypes, stripped.slice(i + 1, i + 121));
      stack.push({ isView: next.isView, isMainActor: next.isMainActor });
      spanStart = i + 1;
      header = "";
    } else if (ch === "}") {
      const cur = stack[stack.length - 1];
      if (i > spanStart) {
        spans.push({ start: spanStart, end: i, isView: cur.isView, isMainActor: cur.isMainActor });
      }
      if (stack.length > 1) stack.pop();
      spanStart = i + 1;
      header = "";
    } else if (ch === ";") {
      header = "";
    } else {
      header += ch;
    }
  }

  const cur = stack[stack.length - 1];
  if (stripped.length > spanStart) {
    spans.push({ start: spanStart, end: stripped.length, isView: cur.isView, isMainActor: cur.isMainActor });
  }

  return spans;
}

/**
 * Looks up the scope state at `offset` using binary search over `spans`.
 * @param {{ start: number, end: number, isView: boolean, isMainActor: boolean }[]} spans
 * @param {number} offset
 * @returns {{ isView: boolean, isMainActor: boolean }}
 */
function scopeAt(spans, offset) {
  let low = 0;
  let high = spans.length - 1;
  while (low <= high) {
    const mid = (low + high) >> 1;
    const span = spans[mid];
    if (offset < span.start) {
      high = mid - 1;
    } else if (offset >= span.end) {
      low = mid + 1;
    } else {
      return span;
    }
  }
  return { isView: false, isMainActor: false };
}

/**
 * Checks whether top-level arguments of a `Text(...)` call include `style: .relative` or `style: .timer`.
 * Returns the character offset of `style:` within `args`, or -1 if absent.
 * @param {string} args
 * @returns {number}
 */
function findRelativeOrTimerStyleArg(args) {
  let parenDepth = 0;
  let bracketDepth = 0;
  let braceDepth = 0;
  let topLevel = "";

  for (let i = 0; i < args.length; i += 1) {
    const ch = args[i];
    if (ch === "(") {
      parenDepth += 1;
      topLevel += " ";
    } else if (ch === ")") {
      parenDepth = Math.max(0, parenDepth - 1);
      topLevel += " ";
    } else if (ch === "[") {
      bracketDepth += 1;
      topLevel += " ";
    } else if (ch === "]") {
      bracketDepth = Math.max(0, bracketDepth - 1);
      topLevel += " ";
    } else if (ch === "{") {
      braceDepth += 1;
      topLevel += " ";
    } else if (ch === "}") {
      braceDepth = Math.max(0, braceDepth - 1);
      topLevel += " ";
    } else if (parenDepth === 0 && bracketDepth === 0 && braceDepth === 0) {
      topLevel += ch;
    } else {
      topLevel += ch === "\n" ? "\n" : " ";
    }
  }

  const match = topLevel.match(/\bstyle\s*:\s*\.(?:relative|timer)\b/);
  return match ? (match.index ?? -1) : -1;
}

/**
 * Runs all 4 SwiftUI static energy/CPU lint guards against one Swift file's source.
 * @param {string} relPath
 * @param {string} content
 * @param {{ allowlist?: Record<string, { pattern: RegExp, reason: string }[]>, knownViewTypes?: Set<string>, knownMainActorTypes?: Set<string> }} [options]
 * @returns {{ file: string, line: number, rule: string, message: string }[]}
 */
export function checkEnergySource(relPath, content, options = {}) {
  const normalized = relPath.replaceAll("\\", "/");
  const allowlist = options.allowlist ?? ALLOWLIST;
  const rawLines = content.split("\n");
  const stripped = stripSwiftCommentsAndStrings(content);
  const lineStarts = buildLineStarts(stripped);
  const spans = buildScopeSpans(stripped, options.knownViewTypes, options.knownMainActorTypes);
  const findings = [];

  // Rule 1: Ban Text(..., style: .relative) and Text(..., style: .timer) outside an explicit justified allowlist.
  if (!isFileAllowed(normalized, "relative-or-timer-text", allowlist)) {
    for (const m of stripped.matchAll(/\bText\s*\(/g)) {
      const openIdx = (m.index ?? 0) + m[0].length - 1;
      const closeIdx = findMatchingParen(stripped, openIdx);
      if (closeIdx < 0) continue;
      const args = stripped.slice(openIdx + 1, closeIdx);
      const styleOffset = findRelativeOrTimerStyleArg(args);
      if (styleOffset < 0) continue;

      const textLine = lineNumberAt(lineStarts, m.index ?? 0);
      const styleLine = lineNumberAt(lineStarts, openIdx + 1 + styleOffset);
      if (
        isInlineAllowed(rawLines, textLine, "relative-or-timer-text") ||
        isInlineAllowed(rawLines, styleLine, "relative-or-timer-text")
      ) {
        continue;
      }

      findings.push({
        file: normalized,
        line: textLine,
        rule: "relative-or-timer-text",
        message:
          "Text(..., style: .relative/.timer) triggers 1 Hz SwiftUI redraws: use a minute-granularity elapsed helper instead",
      });
    }
  }

  // Rule 2: Ban raw TimelineView(.everyMinute and TimelineView(.periodic outside a visibility/away-gated helper.
  if (!isFileAllowed(normalized, "raw-timeline-view", allowlist)) {
    for (const m of stripped.matchAll(/\bTimelineView\s*\(/g)) {
      const openIdx = (m.index ?? 0) + m[0].length - 1;
      const closeIdx = findMatchingParen(stripped, openIdx);
      if (closeIdx < 0) continue;
      const args = stripped.slice(openIdx + 1, closeIdx);
      const badSchedule = args.match(/^\s*(?:\.(?:everyMinute|periodic)\b|(?:EveryMinute|Periodic)TimelineSchedule\b)/);
      if (!badSchedule) continue;

      const timelineLine = lineNumberAt(lineStarts, m.index ?? 0);
      const scheduleLine = lineNumberAt(lineStarts, openIdx + 1 + (badSchedule[0].length - badSchedule[0].trimStart().length));
      if (
        isInlineAllowed(rawLines, timelineLine, "raw-timeline-view") ||
        isInlineAllowed(rawLines, scheduleLine, "raw-timeline-view")
      ) {
        continue;
      }

      findings.push({
        file: normalized,
        line: timelineLine,
        rule: "raw-timeline-view",
        message:
          "raw TimelineView(.everyMinute/.periodic) ticks even while hidden or away: use a visibility/away-gated helper instead",
      });
    }
  }

  // Rule 3: Ban Timer.publish and Timer.scheduledTimer inside SwiftUI views.
  if (!isFileAllowed(normalized, "timer-in-swiftui-view", allowlist)) {
    for (const m of stripped.matchAll(/\bTimer\s*\.\s*(?:publish|scheduledTimer)\b/g)) {
      const offset = m.index ?? 0;
      const scope = scopeAt(spans, offset);
      if (!scope.isView) continue;

      const line = lineNumberAt(lineStarts, offset);
      if (isInlineAllowed(rawLines, line, "timer-in-swiftui-view")) continue;

      findings.push({
        file: normalized,
        line,
        rule: "timer-in-swiftui-view",
        message:
          "Timer.publish / Timer.scheduledTimer inside SwiftUI views keeps running unchecked: use a visibility-gated structured Task loop instead",
      });
    }
  }

  // Rule 4: Flag synchronous disk I/O (Data(contentsOf:) / .write(to:)) inside @MainActor model/view types.
  if (!isFileAllowed(normalized, "main-actor-sync-disk-io", allowlist)) {
    for (const m of stripped.matchAll(/\bData\s*\(\s*contentsOf\s*:|\.\s*write\s*\(\s*to\s*:/g)) {
      const offset = m.index ?? 0;
      const scope = scopeAt(spans, offset);
      if (!scope.isMainActor) continue;

      const line = lineNumberAt(lineStarts, offset);
      if (isInlineAllowed(rawLines, line, "main-actor-sync-disk-io")) continue;

      findings.push({
        file: normalized,
        line,
        rule: "main-actor-sync-disk-io",
        message:
          "synchronous disk I/O (Data(contentsOf:) / .write(to:)) on @MainActor blocks UI frames: run on a background/utility-QoS task instead",
      });
    }
  }

  findings.sort((a, b) => a.line - b.line || a.rule.localeCompare(b.rule));
  return findings;
}

function swiftFiles(dir) {
  return readdirSync(dir).flatMap((name) => {
    const full = join(dir, name);
    if (statSync(full).isDirectory()) return swiftFiles(full);
    return name.endsWith(".swift") ? [full] : [];
  });
}

/**
 * Runs all 4 SwiftUI energy lint checks across the chosen scope (`prkit`, `ios`, or `all`).
 * Pre-scans all Swift sources across PRKit and app so extensions in separate files inherit View/@MainActor isolation.
 * @param {string} repoRoot
 * @param {"prkit" | "ios" | "all"} scope
 */
export function runEnergyCheck(repoRoot, scope = "all") {
  const allRoots = [
    join(repoRoot, "PRKit/Sources"),
    join(repoRoot, "app/PRHub"),
    join(repoRoot, "app/PRHubCore"),
  ];
  const knownViewTypes = new Set();
  const knownMainActorTypes = new Set();
  /** @type {Map<string, string>} */
  const cache = new Map();

  for (const file of allRoots.flatMap(swiftFiles)) {
    const content = readFileSync(file, "utf8");
    cache.set(file, content);
    const { fileViewTypes, fileMainActorTypes } = collectFileTypes(stripSwiftCommentsAndStrings(content));
    for (const name of fileViewTypes) knownViewTypes.add(name);
    for (const name of fileMainActorTypes) knownMainActorTypes.add(name);
  }

  const roots = [];
  if (scope === "prkit" || scope === "all") {
    roots.push(join(repoRoot, "PRKit/Sources"));
  }
  if (scope === "ios" || scope === "all") {
    roots.push(join(repoRoot, "app/PRHub"), join(repoRoot, "app/PRHubCore"));
  }

  const findings = [];
  for (const file of roots.flatMap(swiftFiles)) {
    const rel = relative(repoRoot, file).replaceAll("\\", "/");
    const content = cache.get(file) ?? readFileSync(file, "utf8");
    findings.push(...checkEnergySource(rel, content, { knownViewTypes, knownMainActorTypes }));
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
    console.error(`energy-check: invalid --scope '${scope}' (expected prkit, ios, or all)`);
    process.exit(2);
  }
  const findings = runEnergyCheck(repoRoot, /** @type {"prkit" | "ios" | "all"} */ (scope));
  if (findings.length > 0) {
    for (const f of findings) {
      console.error(`${f.file}:${f.line}: ${f.rule}: ${f.message}`);
    }
    console.error(`energy-check: ${findings.length} SwiftUI energy/CPU violation(s) found (${scope})`);
    process.exit(1);
  }
  console.log(`energy-check: clean (${scope})`);
}
