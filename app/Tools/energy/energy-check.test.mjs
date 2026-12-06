import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { checkEnergySource, runEnergyCheck } from "./energy-check.mjs";

const here = dirname(fileURLToPath(import.meta.url));
const repoRoot = join(here, "../../..");

test("rule 1: bans Text(..., style: .relative) and Text(..., style: .timer), accepts minute helpers and allowlists", () => {
  const bad = checkEnergySource(
    "PRKit/Sources/PRKit/ElapsedRow.swift",
    `
    struct ElapsedRow: View {
        let updatedAt: Date
        var body: some View {
            Text(updatedAt, style: .relative)
            Text(updatedAt, style: .timer)
            Text(
                updatedAt,
                style: .relative
            )
        }
    }
    `
  );
  assert.equal(bad.filter((f) => f.rule === "relative-or-timer-text").length, 3);

  const good = checkEnergySource(
    "PRKit/Sources/PRKit/ElapsedRow.swift",
    `
    struct ElapsedRow: View {
        let updatedAt: Date
        let now: Date
        let format = ThreadTimeFormat()
        var body: some View {
            // Avoid Text(updatedAt, style: .relative) — redraws at 1 Hz.
            let note = "Text(updatedAt, style: .timer)"
            Text(format.ago(updatedAt, now: now))
            Text(updatedAt.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated)))
            Text(updatedAt, style: .date)
            Text(updatedAt, style: .time)
            Text(note)
        }
    }
    `
  );
  assert.deepEqual(good, []);

  const fileAllowlisted = checkEnergySource(
    "PRKit/Sources/PRKit/StopwatchLabel.swift",
    `
    struct StopwatchLabel: View {
        let startedAt: Date
        var body: some View {
            Text(startedAt, style: .timer)
        }
    }
    `,
    {
      allowlist: {
        "relative-or-timer-text": [
          { pattern: /(^|\/)StopwatchLabel\.swift$/, reason: "explicit live stopwatch screen" },
        ],
      },
    }
  );
  assert.deepEqual(fileAllowlisted, []);

  const inlineAllowed = checkEnergySource(
    "PRKit/Sources/PRKit/StopwatchLabel.swift",
    `
    struct StopwatchLabel: View {
        let startedAt: Date
        var body: some View {
            // energy-check: allow relative-or-timer-text: intentional stopwatch readout
            Text(startedAt, style: .timer)
        }
    }
    `
  );
  assert.deepEqual(inlineAllowed, []);

  const bareAllowRejected = checkEnergySource(
    "PRKit/Sources/PRKit/StopwatchLabel.swift",
    `
    struct StopwatchLabel: View {
        let startedAt: Date
        var body: some View {
            // energy-check: allow
            Text(startedAt, style: .relative)
            // energy-check: allow relative-or-timer-text
            Text(startedAt, style: .timer)
        }
    }
    `
  );
  assert.equal(bareAllowRejected.filter((f) => f.rule === "relative-or-timer-text").length, 2);
});

test("rule 2: bans raw TimelineView(.everyMinute/.periodic), accepts paused animations and visibility-gated helpers", () => {
  const bad = checkEnergySource(
    "PRKit/Sources/PRKit/ClockBanner.swift",
    `
    struct ClockBanner: View {
        var body: some View {
            TimelineView(.everyMinute) { ctx in
                Text(ctx.date.formatted())
            }
            TimelineView(.periodic(from: .now, by: 60)) { ctx in
                Text(ctx.date.formatted())
            }
            TimelineView(
                .everyMinute
            ) { _ in EmptyView() }
            TimelineView(EveryMinuteTimelineSchedule()) { _ in EmptyView() }
            TimelineView(PeriodicTimelineSchedule(from: .now, by: 30)) { _ in EmptyView() }
        }
    }
    `
  );
  assert.equal(bad.filter((f) => f.rule === "raw-timeline-view").length, 5);

  const good = checkEnergySource(
    "PRKit/Sources/PRKit/ClockBanner.swift",
    `
    struct ClockBanner: View {
        let paused: Bool
        var body: some View {
            // Never use TimelineView(.everyMinute) directly.
            TimelineView(.animation(paused: paused)) { _ in
                EmptyView()
            }
            TimelineView(EveryMinuteUnlessAway(isVisible: !paused)) { _ in
                EmptyView()
            }
        }
    }
    `
  );
  assert.deepEqual(good, []);

  const helperAllowlisted = checkEnergySource(
    "PRKit/Sources/PRKit/VisibilityTimelineHelper.swift",
    `
    struct VisibilityTimelineHelper<Content: View>: View {
        let content: () -> Content
        var body: some View {
            TimelineView(.everyMinute) { _ in content() }
        }
    }
    `,
    {
      allowlist: {
        "raw-timeline-view": [
          { pattern: /(^|\/)VisibilityTimelineHelper\.swift$/, reason: "canonical visibility-gated wrapper" },
        ],
      },
    }
  );
  assert.deepEqual(helperAllowlisted, []);
});

test("rule 3: bans Timer.publish and Timer.scheduledTimer inside SwiftUI views, accepts structured Tasks and non-View types", () => {
  const bad = checkEnergySource(
    "app/PRHub/Views/PollingView.swift",
    `
    struct PollingView: View {
        private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
        var body: some View {
            Text("Polling")
                .onAppear {
                    _ = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in }
                }
        }
    }

    extension PollingView {
        func startLegacyTimer() {
            _ = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { _ in }
        }
    }

    extension View {
        func badModifier() -> some View {
            _ = Timer.publish(every: 5, on: .main, in: .common)
            return self
        }
    }
    `
  );
  assert.equal(bad.filter((f) => f.rule === "timer-in-swiftui-view").length, 4);

  const crossFileViewBuilder = checkEnergySource(
    "PRKit/Sources/PRKit/RemoteView+Extra.swift",
    `
    extension RemoteView {
        @ViewBuilder
        var tickingHeader: some View {
            let _ = Timer.publish(every: 2, on: .main, in: .common)
            EmptyView()
        }
    }
    `
  );
  assert.equal(crossFileViewBuilder.filter((f) => f.rule === "timer-in-swiftui-view").length, 1);

  const good = checkEnergySource(
    "app/PRHub/Views/PollingView.swift",
    `
    struct PollingView: View {
        @Environment(\\.scenePhase) private var scenePhase
        var body: some View {
            Text("Polling")
                .task(id: scenePhase) {
                    guard scenePhase == .active else { return }
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(60))
                    }
                }
        }
    }

    struct GenericBox<Content: View> {
        let timer = Timer.publish(every: 60, on: .main, in: .common)
    }

    final class NonViewScheduler {
        func start() {
            _ = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in }
        }
    }
    `
  );
  assert.deepEqual(good, []);

  const inlineAllowed = checkEnergySource(
    "app/PRHub/Views/SpecialTimerView.swift",
    `
    struct SpecialTimerView: View {
        // energy-check: allow timer-in-swiftui-view: hardware calibration requires RunLoop timer
        private let timer = Timer.publish(every: 1, on: .main, in: .common)
        var body: some View { EmptyView() }
    }
    `
  );
  assert.deepEqual(inlineAllowed, []);
});

test("rule 4: flags Data(contentsOf:) and .write(to:) on @MainActor types/views, accepts off-main-actor I/O", () => {
  const bad = checkEnergySource(
    "app/PRHubCore/App/CacheModel.swift",
    `
    @Observable
    @MainActor
    final class CacheModel {
        func load(from url: URL) -> Data? {
            try? Data(contentsOf: url)
        }

        func save(_ data: Data, to url: URL) {
            Task {
                try? data.write(
                    to: url,
                    options: .atomic
                )
            }
        }
    }

    struct CacheView: View {
        let url: URL
        var body: some View {
            Button("Load") {
                _ = try? Data(contentsOf: url)
            }
        }
    }

    @MainActor
    func syncMainActorRead(url: URL) -> Data? {
        try? Data(contentsOf: url)
    }

    final class MixedHelper {
        func bounceToMain(data: Data, url: URL) async {
            await MainActor.run {
                try? data.write(to: url)
            }
            Task.detached { @MainActor in
                _ = try? Data(contentsOf: url)
            }
        }
    }
    `
  );
  assert.equal(bad.filter((f) => f.rule === "main-actor-sync-disk-io").length, 6);

  const crossFileMainActorExtension = checkEnergySource(
    "PRKit/Sources/PRKit/PRsModel+Disk.swift",
    `
    extension PRsModel {
        func badSave(_ data: Data, to url: URL) {
            try? data.write(to: url, options: .atomic)
        }
    }
    `,
    { knownMainActorTypes: new Set(["PRsModel"]) }
  );
  assert.equal(crossFileMainActorExtension.filter((f) => f.rule === "main-actor-sync-disk-io").length, 1);

  const good = checkEnergySource(
    "PRKit/Sources/PRKitCore/DiskStore.swift",
    `
    public struct DiskStore: Sendable {
        public func read(_ url: URL) -> Data? {
            try? Data(contentsOf: url, options: .mappedIfSafe)
        }

        public func write(_ data: Data, to url: URL) throws {
            try data.write(to: url, options: .atomic)
        }
    }

    actor BackgroundArchive {
        func snapshot(from url: URL, to dest: URL) throws {
            let bytes = try Data(contentsOf: url)
            try bytes.write(to: dest, options: .atomic)
        }
    }

    @MainActor
    final class SafeModel {
        func saveOffMain(_ data: Data, to url: URL) {
            Task.detached(priority: .utility) {
                if !data.isEmpty {
                    try? data.write(to: url, options: .atomic)
                }
            }
        }

        func readOnGlobalQueue(from url: URL) {
            DispatchQueue.global(qos: .utility).async {
                _ = try? Data(contentsOf: url)
            }
        }

        nonisolated static func readOffMain(_ url: URL) -> Data? {
            try? Data(contentsOf: url)
        }
    }
    `
  );
  assert.deepEqual(good, []);

  const inlineAllowed = checkEnergySource(
    "app/PRHubCore/App/TinySyncConfig.swift",
    `
    @MainActor
    final class TinySyncConfig {
        func writeFlag(_ data: Data, to url: URL) {
            // energy-check: allow main-actor-sync-disk-io: tiny synchronous crash-marker file
            try? data.write(to: url, options: .atomic)
        }
    }
    `
  );
  assert.deepEqual(inlineAllowed, []);
});

test("SwiftLint config mirrors global energy rules", () => {
  const config = readFileSync(join(repoRoot, ".swiftlint.yml"), "utf8");
  assert.match(config, /\benergy_no_relative_or_timer_text:/);
  assert.match(config, /\benergy_no_raw_timeline_view:/);
});

test("live repository passes energy-check across prkit and ios scopes with zero violations", () => {
  const findings = runEnergyCheck(repoRoot, "all");
  assert.deepEqual(findings, []);
});
