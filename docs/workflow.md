# CI workflow

PRHub's CI follows Jai's personal CI standard ([personal-ci-standard.md](https://github.com/jai/skills/blob/main/jstack/skills/personal-projects/references/personal-ci-standard.md), Part 1). This file is the standard's Part 2 for this repo: what PRHub runs, where, and each deviation from Part 1 with its reason.

## Runners

- **GitHub-hosted Ubuntu** runs everything that needs no Mac: `lint-ios` and `lint-prkit` (on `ubuntu-24.04`: SwiftLint's Linux build needs libxml2.so.2), `lint-worker`, `lint-workflows`, `test-unit-worker`, `test-integration-worker`, `generate-release-candidate`, the `release` job of `release`, `deploy-worker` and `notify-update-available`. GitHub discards each VM after its job.
- **GitHub-hosted Macs** (`runs-on: xcode-27`) run the Mac work: `build-ios`, the `swift test` workflows, `test-ui-ios`, `test-ui-prkit` and `test-ui-mac`. GitHub discards each VM after its job (see "Disk use").
- Only pushes to `main`, RC tags, the clock and a dispatch (on a branch, to prove a change before it lands) start workflows. Every lint and test workflow that a push to `main` runs can also be dispatched (see "Lanes before a merge"). A push runs the UI tests of the component it changed: `app/**` runs `test-ui-ios` and `test-ui-mac`, `PRKit/**` runs `test-ui-prkit`, on every device, as a release candidate does. Each app or kit runs only its own UI tests (Jai, 2026-12-03). No workflow runs on a pull request, so no fork's code reaches the home lab.
- **This repo is public, so every job runs on GitHub's runners, never on Jai's Macs** (Jai, 2026-11-25). That includes the Mac UI tests, which control the screen of the Mac they run on.

## Components

| Component | What it is | Release tag |
| --- | --- | --- |
| `ios` | The iPhone, iPad and Mac app (`app/`). It contains PRKit. | `ios-v<version>` |
| `worker` | The Cloudflare Worker `prhub` (`worker/`, `agent/`, `deploy/hosted/`) | `worker-v<version>` |
| `prkit` | The Swift package that other apps use (`PRKit/`, `Package.swift`): PRKitCore, PRKitDesign, PRKit and FeatureKit | `v<version>` |

- `PRHubCore` in `Package.swift` is not a component. It is the app's shared logic (`app/PRHubCore`), in the package so that `swift test` can test it.
- The app contains PRKit, so a PRKit change also makes an `ios` RC; PRKit tests itself on pushes touching `PRKit/` and on `rc-prkit-*` releases, without duplicating PRKit suites inside `rc-ios-*` releases.

## Clock

The release-clock Worker (jai/ci `worker/release-clock`, its `TARGETS` in `wrangler.jsonc`) starts `generate-release-candidate` every 3 hours (`every: 180`: 00:00, 03:00, … UTC) and `notify-update-available` every hour (minute 0), through `workflow_dispatch`.
Manual library validation selects `component=prkit` on `generate-release-candidate`; the clock retains the default
`all`. The other matrix entries skip candidate creation when one component is selected.

## How a workflow reads

Each lint and test workflow has the same three parts, in this order:

1. **Prepare**: the checkout, the tools (Node, or mise for the pinned tools), the npm dependencies, and for each UI workflow a Simulator of the job's own.
2. **Test** (or lint, or build): one make target, the workflow's own name. The make target is what a person runs locally.
3. **Clean up**: only what lives outside the runner's work folder. The work folder itself goes with the runner (see "Disk use").

Each test workflow runs one test layer of one component. Each push workflow runs on the paths of its component, the Makefile and its own file; lint workflows also run when their lint configuration changes.

## Test matrix

| Component | Lint | Unit | Integration | UI | Deploy |
| --- | --- | --- | --- | --- | --- |
| `ios` | `lint-ios` (with `build-ios`): push, RC | `test-unit-ios`: push, RC | `test-integration-ios`: push, RC | `test-ui-ios`, `test-ui-mac`: push, RC | Xcode Cloud: `ios-v` tag |
| `worker` | `lint-worker`: push, RC | `test-unit-worker`: push, RC | `test-integration-worker`: push, RC | | `deploy-worker`: `worker-v` tag |
| `prkit` | `lint-prkit`: push, prkit RC | `test-unit-prkit`: push, prkit RC | `test-integration-prkit`: push, prkit RC | `test-ui-prkit`: push, prkit RC | None: apps get the `v` tag with Swift Package Manager |

- **Unit**: `swift test` on `PRHubUnitTests` and `PRKitUnitTests`; Vitest project `unit` in `worker/` and `agent/`. No app host, storage or network.
- **Integration**: `swift test` on `PRHubIntegrationTests` (persistence, Keychain, contract fixtures) and `PRKitIntegrationTests` (persistence, contract fixtures, bundled fonts, and the AppKit checks of `PRKit/Tests/PRKitRenderingTests`); Vitest projects `integration-node` and `integration-runtime` (workerd) in `worker/`, and `integration` in `agent/` (a real git and a local server). Outside services are stubbed.
- **UI**: `make test-ui-prkit` runs `PRKitRenderingTests` (library rendering) then `PRKitUITests` (native gestures, navigation and the review keyboard). Sources live under `PRKit/Tests`; the controlled PRHub app is their test host. Rendering constructs direct library models with canonical in-memory storage support, while interaction tests share only PRHub's launch/navigation support and sample host. `make test-ui-ios` runs `PRHubRenderingTests` (app build settings and account-sheet width) then `PRHubUITests` (Settings, onboarding, account, sample and link wiring). Each rendering plan runs serially without retries; each interaction plan runs serially on the same owned Simulator and retries a failing test once. Both workflows run on iPhone 17 and iPad Pro 13-inch Simulators. PRHub's plans select their complete named target. PRKit's interactions are split by device: an iPhone runs `PRKitUITests`, and an iPad runs `PRKitUITests-iPad`, only the tests whose behaviour differs by size class or layout (split view, sidebar, pointer, handedness, iPad-only screens and edges); a flow that acts the same on any screen runs on the iPhone only, and a test that types or shows the keyboard runs on both, unless it skips on one device. `make test-ui-prkit` picks the plan from the Simulator's device type. Each of the two plans lists its tests (`selectedTests`), and `scripts/ui_test_devices.py check`, run by `lint-prkit` and by `lint-ios` (which an edit to the plans in `app/` starts), fails on a UI test that neither lists, so a new test declares iPhone, iPad or both (jai/prhub#208). The app UI target does not include library assertion sources.
- **Mac UI**: `make test-ui-mac` runs `PRHubMacUITests`, what only the Mac app's own windows show and no Simulator does: the PRs window's toolbar and the Feedback window it opens, a PR card lifting under the pointer, and a PR link from another app opening in the window that is open. It runs on a hosted Mac's desktop, serially, with the app signed to run on that Mac only, retries a failing test once, and stops and fails a test that hangs after 2 minutes. These tests control the screen, so nobody runs them by hand on Jai's Macs (`AGENTS.md`, "Tests on Jai's Macs"). To run them on a branch: `gh workflow run test-ui-mac.yml -R jai/prhub --ref <branch>`.
- **End-to-end**: `PRHubE2ETests.xctestplan` and `PRHubE2EPairingTests.xctestplan` need a paired deployed Worker; a person runs them. Tester Army (`e2e/`) is started by hand.
- **Not in CI**: `PRHubPerformanceTests.xctestplan` needs a physical device.
- `deploy-worker` deploys with `wrangler deploy` (`deploy/hosted/wrangler.jsonc`) and then checks that the live Worker answers. Xcode Cloud's "PRHub TestFlight Internal and External" starts on the `ios-v` tag and archives and uploads; `app/ci_scripts/ci_post_clone.sh` generates the project for it. It also sends each build to Apple's Beta App Review; Apple's approval puts it in the Public group. Every release is a new version, so every build waits for a review (about 7-16 hours in December 2026). The hourly `notify-update-available` logs each recent build's external state, writes the build external testers wait for as `publicPending`, and fails when the newest build external testers wait for was rejected or was not sent for review 2 hours after upload (Apple allows six submissions in 24 hours). A dispatch off `main` is a dry run.
- **An `ios` release confirms that Xcode Cloud started.** GitHub's event for a tag does not always reach Xcode Cloud (`ios-v0.37.0` never built; jai/ci, `docs/xcode-cloud-start`). After the `release` job pushes the `ios-v` tag, `release/confirm-xcode-cloud-run.mjs` asks App Store Connect for a run on that tag for 3 minutes. With none, it deletes the tag and pushes the same tag object again, at most twice; with none after that, the job fails and says what to do. The GitHub Release is made only after a run exists, so a tag that is pushed again never has a Release. Nothing else in this repo starts on an `ios-v` tag. The job can be re-run: it keeps the tag that is there and looks again. `node release/confirm-xcode-cloud-run.mjs <tag> --dry-run` looks once and pushes nothing.
- This repo is public. Each `lint-<component>` runs gitleaks on its component's files.

## Test pyramid and RC escapes

`scripts/test_pyramid.py` (the same file in each personal repo) counts each component's tests per layer from `test-layers.json`, which maps every test folder to the runner and layer it runs in. Each component's lint fails when a layer gets more tests than a lower one beyond the gaps recorded in its `baseline`, or when a file declares tests that no suite owns. `python3 -I scripts/test_pyramid.py count --files` lists the counts; `suspects` lists files that may sit in the wrong layer; `baseline` records a gap that shrank.

A test that first fails at a release candidate escaped the push checks. Its fix commit carries the trailer `RC-Escape: <TestClass/testMethod>`, adds a test in a lower layer that fails without the fix: a push runs its component's whole UI suite, so there is no selection file to change. Lint checks each such commit of the push (`escapes`).

## Lanes before a merge

A merge runs on `main` every workflow whose push filter matches its diff, so those are the lanes to pass on the branch first. `node release/pr-lanes.mjs <base> <head>` lists them from each workflow's own `on.push` filter, never from a typed list; `--dispatch <branch>` also starts each one on the branch with `gh workflow run`, and starts none unless every lane is a `test-*` or `lint-*` workflow with `workflow_dispatch`. A filter it cannot read fails the run instead of dropping a lane. `release/pr-lanes.test.mjs` (in `lint-workflows`) fails when a lane that a push to `main` runs has no `workflow_dispatch`. Why: #173 merged after six hand-picked lanes passed, but `test-ui-ios`, which could not be dispatched, failed on `main` (jai/prhub#168). Jai, 2026-12-14.

## Release order

`generate-release-candidate` tags the current head of `main`. Component paths determine the next version, while the tested source tree includes every current test-host fix. Git-cliff uses `--unreleased` to bump from the newest component release tag even when that tag points to a commit outside the component paths. Nothing is cut while the component paths match that tag (`release/next-candidate.sh`), and git-cliff skips each revert since that tag together with the commit it reverts, so a change and its revert bump nothing even after later commits on shared paths such as `Makefile`.

`release` runs the checks of the RC's component in its own run, cheapest first. Lint and unit tests start together; integration waits for its unit tests. On a `prkit` RC, `test-ui-prkit` waits for `lint-prkit`, `test-unit-prkit` and `test-integration-prkit`. On an `ios` RC, `test-ui-ios` and `test-ui-mac` run beside each other after `lint-ios`, `test-unit-ios` and `test-integration-ios` pass, without re-running PRKit's suites. Worker RCs skip all UI workflows. The final `release` job requires every check that ran to pass.

## Make targets

| Target | Runs |
| --- | --- |
| `make fix FILES="<files>"` | swiftformat and `swiftlint --fix` (Swift), oxfmt and `oxlint --fix` (TypeScript and JavaScript in `worker/` and `agent/`), `make -C app design` (DESIGN.md) |
| `make lint-ios` | SwiftFormat, SwiftLint with the DESIGN.md token rules, the design-token check, [apple-lint](https://github.com/jai/apple-lint) (`.apple-lint.json`), shellcheck, gitleaks, and the PRKit UI plans' device check (`scripts/ui_test_devices.py`, as in `lint-prkit`) |
| `make lint-prkit` | SwiftFormat, SwiftLint with the DESIGN.md token rules, the typography check, apple-lint, gitleaks, and the check that every PRKit UI test is in a device's plan (`scripts/ui_test_devices.py`) |
| `make lint-worker` | oxfmt, oxlint, production and test tsc, shellcheck, gitleaks |
| `make lint-workflows` | actionlint, shellcheck on `release/next-candidate.sh` |
| `make build-ios` | The app for the iOS Simulator and the Mac, unsigned |
| `make test-unit-ios` | `swift test --filter PRHubUnitTests` |
| `make test-integration-ios` | `swift test --filter PRHubIntegrationTests` |
| `make test-ui-ios` | The rendering plan, then the UI plan (`SIMULATOR=<udid>` or `SIM_NAME=<name>` picks the Simulator) |
| `make test-ui-mac` | The Mac UI plan, on the desktop of the Mac it runs on. CI's; not in `make all-tests` |
| `make test-unit-prkit` | `swift test --filter PRKitUnitTests` |
| `make test-integration-prkit` | `swift test --filter PRKitIntegrationTests` |
| `make test-ui-prkit` | PRKit rendering, then native library interactions, using the same Simulator selection |
| `make test-unit-worker` | The Worker's and the agent's unit tests |
| `make test-integration-worker` | The Worker's storage, contract and workerd tests, and the agent's integration tests |
| `make lint` | All lint targets |
| `make all-tests` | All test targets except `test-ui-mac` |

- The Swift test targets use four build jobs by default; `SWIFT_JOBS=2` limits local validation when sharing a Mac.
- The worker targets need `npm ci` in `worker/` and `agent/` first, as in any npm project; the workflows do it in their prepare step.
- The Xcode targets generate `app/PRHub.xcodeproj` (gitignored) from `app/project.yml` and copy `app/Package.resolved`, the app's package pins, into it. Without that file, Xcode writes the app's pins (PostHog too) into the root `Package.resolved`, which belongs to `swift test` on `Package.swift`. Xcode Cloud's `ci_post_clone.sh` does the same copy.

## Hooks

- **Before each commit** (`.pre-commit-config.yaml`, run by prek): `make fix` on the staged files, whose fixes go back into the commit (with the regenerated design tokens when DESIGN.md is staged); then `make lint-<component>` for each component with staged files; and a check that the author is not a work address. prek sets unstaged changes aside while the hooks run, but not untracked files, so a component's lint also reads untracked files in its folders.
- **Before each push**: `make test-unit-<component>` for each component the push changes. The Swift hooks clear git's repo-local variables first (`git rev-parse --local-env-vars`): in a worktree they would send SwiftPM's package checkouts into this repo.
- **Claude Code**: `.claude/hooks/block-no-verify.py` stops a `git commit` or `git push` with `--no-verify`, `-n` or `SKIP=`. `.claude/hooks/fix-edited-file.py` runs `make fix` on each file an agent edits.
- Orca installs the git hooks in each new worktree (`orca.yaml`).

## Superseded main checks

Main app and kit checks share a per-workflow, per-ref concurrency group. A newer main push cancels that workflow's
older pending/running main check, keeping the hosted Mac slots from replaying obsolete commits. Reusable checks on
RC tags have separate groups and never cancel in progress; release serialization still holds through all gates.

## Disk use

All jobs use GitHub-hosted runners: native Swift and UI checks use `xcode-27`, and Linux checks and release metadata use hosted Ubuntu. GitHub discards each job's VM, including the checkout, build products, tool/download caches and any simulator left by an interrupted cleanup.

Native Xcode builds default to two compiler jobs (`JOBS=2`). The hosted arm64 Mac has [3 cores and 7 GB RAM](https://docs.github.com/en/actions/reference/runners/github-hosted-runners); UI jobs use one owned simulator, with parallel testing disabled for both rendering and interactions. This avoids the extra booted clone that timed out initializing Accessibility during the first hosted PRKit iPad run. UI jobs delete their own simulator in their cleanup step; `test-ui-mac` uses none and has no cleanup step. On failure, original result bundles and diagnostics go to a GitHub artifact for 1 day; successful jobs upload no test evidence.

## Deviations from Part 1

Each names what it changes, why, and Jai's approval.

- **`prkit` releases as `v<version>`**, not `prkit-v<version>`. Swift Package Manager reads only `v<version>` tags, and Agent Pager pins PRKit by version. Approved by Jai, 2026-11-29.
- **`lint-ios` has a second job, `build-ios`**, and `make build-ios` is a target Part 1 does not list. Part 1 asks for builds of every shipped target on each push, and has no build workflow. Approved by Jai, 2026-11-29.
- **`test-ui-mac.yml`** is a separate workflow outside the standard table so Mac desktop UI runs alongside Simulator UI without requiring a Simulator. Approved by Jai, 2026-11-29.
- **`resolve-packages.yml`** runs on `renovate/**` branches to keep root and app `Package.resolved` lockfiles synchronized before checks run (Renovate Swift model). Approved by Jai, 2026-11-29.
- **`automerge-renovate.yml`** is switched off: it does nothing unless the repository variable `AUTOMERGE_RENOVATE` is `on`, which waits for Jai's decision. Switched on, it squash-merges a Renovate PR as soon as `resolve-packages`, `lint-ios`, `test-unit-ios` and `test-unit-prkit` have passed on its last commit. Renovate's hosted service merges only at its next visit, hours later.
- **`test-ui-ios` and `test-ui-prkit` also run their app-hosted rendering plans.** Its checks are UI-layer: they need the app on a Simulator. Folding it in keeps one make target per workflow, and the release still gates it. Approved by Jai, 2026-11-29.
- **`notify-update-available` runs `release/app-latest.test.mjs` before each run.** `release/` belongs to no component, so no test workflow covers it. Approved by Jai, 2026-11-29.
- **The `release` job confirms Xcode Cloud's run before the GitHub Release, and runs `release/confirm-xcode-cloud-run.test.mjs` before it tags an `ios` release.** Part 1 has the tag start Xcode Cloud and checks nothing. Approved by Jai, 2026-11-25 ("Yes, but keep it clean").
- **`.claude/hooks/fix-edited-file.py`** is a Claude Code hook that Part 1 does not list. Approved by Jai, 2026-11-29.
- **Test pyramid and RC-escape checks in lint.** Each `lint-<component>` also runs `scripts/test_pyramid.py check` (fails on a new or growing layer inversion against `test-layers.json`) and `escapes` (an `RC-Escape:` fix commit must add a lower-layer test). Part 1 has no such check. Why: iOS RC 1.40.4/1.41.0 failed on a Mac UI test the push selection skipped (2705285b). Approved by Jai, 2026-12-12, Agent Pager question q_01M9KWC921AH03A1706N8WCGMG: "Approve all three changes now".

## Open questions

- **`release/app-latest.test.mjs` and `release/confirm-xcode-cloud-run.test.mjs`**: move them into `test-unit-worker`, or give `release/` a test workflow?

## Not in CI

- The self-host kit (`deploy/setup.sh`, `deploy/wrangler.template.jsonc`, `deploy/github-app/`). The code stays.
- Tester Army (`e2e/`). Jai starts it by hand.
