import test from "node:test";
import assert from "node:assert/strict";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { checkChatTheme, checkMacWindowScaling, checkSource, runTypeCheck } from "./type-check.mjs";

const here = dirname(fileURLToPath(import.meta.url));
const repoRoot = join(here, "../../..");

test("rejects raw system text styles and accepts AppFont tokens", () => {
  const bad = checkSource(
    "PRKit/Sources/PRKit/SampleView.swift",
    `
    struct SampleView: View {
        var body: some View {
            Text("Hi").font(.body)
            Text("Meta").font(.system(.caption))
        }
    }
    `
  );
  assert.equal(bad.filter((f) => f.rule === "system-style").length, 2);

  const good = checkSource(
    "PRKit/Sources/PRKit/SampleView.swift",
    `
    struct SampleView: View {
        var body: some View {
            Text("Hi").font(.appFootnote)
            Text("Code").font(.app(.caption, design: .monospaced))
        }
    }
    `
  );
  assert.deepEqual(good, []);
});

test("rejects fixed point sizes, UIFont/NSFont literals, and unscaled custom fonts", () => {
  const bad = checkSource(
    "app/PRHub/Views/BadFonts.swift",
    `
    let a = Font.system(size: 14)
    let b = Font.custom("Helvetica", fixedSize: 13)
    let c = Font.custom("Helvetica", size: 13)
    let d = NSFont.systemFont(ofSize: 13)
    let e = UIFont(name: "Menlo", size: 12)
    `
  );
  assert.equal(bad.filter((f) => f.rule === "fixed-size").length, 4);
  assert.equal(bad.filter((f) => f.rule === "unscaled-custom-font").length, 1);

  const scaledCustom = checkSource(
    "app/PRHub/Views/GoodCustom.swift",
    `let ok = Font.custom("MyFace", size: 13, relativeTo: .footnote)`
  );
  assert.deepEqual(scaledCustom, []);
});

test("rejects weights outside regular and semibold", () => {
  const bad = checkSource(
    "PRKit/Sources/PRKit/Weights.swift",
    `
    Text("A").font(.appFootnote.weight(.medium))
    Text("B").font(.appFootnote).bold()
    Text("C").fontWeight(.heavy)
    `
  );
  assert.equal(bad.filter((f) => f.rule === "off-weight").length, 3);

  const good = checkSource(
    "PRKit/Sources/PRKit/Weights.swift",
    `
    Text("A").font(.appFootnote.weight(.semibold))
    Text("B").font(.appCaption.weight(isOn ? .semibold : .regular))
    `
  );
  assert.deepEqual(good, []);
});

test("rejects off-level AppFont tokens outside DESIGN.md hierarchy", () => {
  const bad = checkSource(
    "PRKit/Sources/PRKit/Levels.swift",
    `
    Text("A").font(.appBody)
    Text("B").font(.appHeadline)
    Text("C").font(.appTitle2)
    Text("D").font(.appCallout)
    Text("E").font(.appSubheadline)
    Text("F").font(.appTitle3)
    Text("G").font(.app(.body, design: .monospaced))
    Text("H").font(.app(.callout))
    `
  );
  assert.equal(bad.filter((f) => f.rule === "off-level").length, 8);

  const good = checkSource(
    "PRKit/Sources/PRKit/Levels.swift",
    `
    Text("A").font(.appTitle3.weight(.semibold))
    Text("B").font(.appSubheadline.weight(.semibold))
    Text("C").font(.appFootnote)
    Text("D").font(.appFootnote.weight(.semibold))
    Text("E").font(.appCaption)
    Text("F").font(.appCaption2.weight(.semibold))
    `
  );
  assert.deepEqual(good, []);
});

test("rejects Dynamic Type clamping and minimumScaleFactor", () => {
  const bad = checkSource(
    "PRKit/Sources/PRKit/Clamp.swift",
    `
    Text("Clamped").dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    Text("Shrunk").minimumScaleFactor(0.7)
    `
  );
  assert.equal(bad.filter((f) => f.rule === "dynamic-type-cap").length, 2);
});

test("flags unguarded @ScaledMetric on macOS and accepts guarded iOS/macOS pair", () => {
  const bad = checkSource(
    "PRKit/Sources/PRKit/Badge.swift",
    `
    struct Badge: View {
        @ScaledMetric(relativeTo: .footnote) private var size: CGFloat = 16
        var body: some View { EmptyView() }
    }
    `
  );
  assert.equal(bad.filter((f) => f.rule === "unguarded-scaled-metric").length, 1);

  const good = checkSource(
    "PRKit/Sources/PRKit/Badge.swift",
    `
    struct Badge: View {
        #if os(macOS)
            private var size: CGFloat { 16 * MacTextSize.scale }
        #else
            @ScaledMetric(relativeTo: .footnote) private var size: CGFloat = 16
        #endif
        var body: some View { EmptyView() }
    }
    `
  );
  assert.deepEqual(good, []);

  const phoneOnly = checkSource(
    "PRKit/Sources/PRKit/Phone/PhoneBadge.swift",
    `@ScaledMetric(relativeTo: .footnote) private var size: CGFloat = 16`
  );
  assert.deepEqual(phoneOnly, []);
});

test("blocks Font.appleSize leaks outside AppFont.swift", () => {
  const bad = checkSource(
    "PRKit/Sources/PRKit/CodeView.swift",
    `let step = Font.appleSize(.footnote) - 12`
  );
  assert.equal(bad.filter((f) => f.rule === "ios-base-size-leak").length, 1);

  const inAppFont = checkSource(
    "PRKit/Sources/PRKitDesign/AppFont.swift",
    `if token.size == appleSize(style) { return .system(style) }`
  );
  assert.deepEqual(inAppFont, []);
});

test("requires heading font level on .isHeader views", () => {
  const bad = checkSource(
    "PRKit/Sources/PRKit/Header.swift",
    `
    Text("Section")
        .font(.appCaption)
        .accessibilityAddTraits(.isHeader)
    `
  );
  assert.equal(bad.filter((f) => f.rule === "heading-level").length, 1);

  const good = checkSource(
    "PRKit/Sources/PRKit/Header.swift",
    `
    Text("Section")
        .font(.appSubheadline.weight(.semibold))
        .accessibilityAddTraits(.isHeader)
    `
  );
  assert.deepEqual(good, []);
});

test("honors comments and type-check: allow opt-outs", () => {
  const commented = checkSource(
    "PRKit/Sources/PRKit/Commented.swift",
    `
    // Never use .font(.body) or .system(size: 14)
    /* .font(.headline) */
    // type-check: allow scaled avatar initials
    // swiftlint:disable:next design_font - scaled avatar initials
    Text("JG").font(.system(size: size * 0.38, weight: .semibold))
    `
  );
  assert.deepEqual(commented, []);
});

test("enforces all ChatTypography roles and non-static ChatTheme.prHub", () => {
  const bad = checkChatTheme(
    "PRKit/Sources/PRKit/ChatTheme+PRHub.swift",
    `
    public extension ChatTheme {
        static let prHub = ChatTheme(font: { Font.app($0) })
    }
    `
  );
  assert.equal(bad.filter((f) => f.rule === "chat-theme-typography").length, 4);
  assert.equal(bad.filter((f) => f.rule === "static-chat-theme").length, 1);

  const good = checkChatTheme(
    "PRKit/Sources/PRKit/ChatTheme+PRHub.swift",
    `
    public extension ChatTheme {
        static var prHub: ChatTheme {
            ChatTheme(
                font: { Font.app($0) },
                typography: ChatTypography(
                    meta: ChatTextStyle(font: .appCaption),
                    objectTitle: ChatTextStyle(font: .appSubheadline.weight(.semibold)),
                    body: ChatTextStyle(font: .appFootnote),
                    control: ChatTextStyle(font: .appFootnote.weight(.semibold))
                )
            )
        }
    }
    `
  );
  assert.deepEqual(good, []);
});

test("enforces .macTextScaled(...) and non-static ChatTheme on macOS windows", () => {
  const missingScale = checkMacWindowScaling(
    "app/PRHub/Mac/NewWindow.swift",
    `
    struct NewWindow: View {
        var body: some View { Text("Hi").font(.appFootnote) }
    }
    `
  );
  assert.equal(missingScale.filter((f) => f.rule === "mac-window-text-scaling").length, 1);

  const staticTheme = checkSource(
    "app/PRHub/Mac/NewWindow.swift",
    `
    struct NewWindow: View {
        private static let theme: ChatTheme = ChatTheme.prHub
        var body: some View { EmptyView().macTextScaled() }
    }
    `
  );
  assert.equal(staticTheme.filter((f) => f.rule === "static-chat-theme").length, 1);
});

test("live repository passes type-check across prkit and ios scopes with zero violations", () => {
  const findings = runTypeCheck(repoRoot, "all");
  assert.deepEqual(findings, []);
});
