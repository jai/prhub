# PRHub's make targets: the ones docs/workflow.md lists, and no others. Each CI workflow runs the target of its name.
#
#   make fix FILES="<files>"      each lint tool's own fixes on those files (the pre-commit hook passes the staged ones)
#   make lint-ios                 SwiftFormat, SwiftLint with the DESIGN.md token rules, the design-token check, apple-lint,
#                                 shellcheck, gitleaks
#   make lint-prkit               SwiftFormat, SwiftLint with the DESIGN.md token rules, typography check, apple-lint, gitleaks
#   make lint-worker              oxfmt, oxlint, tsc, shellcheck, gitleaks (needs `npm ci` in worker/ and agent/)
#   make lint-workflows           actionlint, shellcheck on release/next-candidate.sh
#   make build-ios                compiles the app for the iOS Simulator and the Mac (lint-ios.yml's build job)
#   make test-unit-ios            swift test on PRHubUnitTests
#   make test-integration-ios     swift test on PRHubIntegrationTests: app persistence and Keychain
#   make test-ui-ios              the app-hosted rendering plan, then the UI plan, on one Simulator (SIMULATOR or SIM_NAME)
#   make test-ui-mac              the Mac app's own windows (PRHubMacUITests); it controls the screen of the Mac it
#                                 runs on, so CI runs it (test-ui-mac.yml) and it is not in all-tests
#   make test-unit-prkit          swift test on PRKitUnitTests
#   make test-integration-prkit   swift test on PRKitIntegrationTests: persistence, contracts, fonts, AppKit rendering
#   make test-ui-prkit            PRKit rendering, then native interactions on 2 clones of a Simulator (SIMULATOR or SIM_NAME)
#   make test-unit-worker         Worker and agent unit tests (needs `npm ci` in worker/ and agent/)
#   make test-integration-worker  Worker storage and workerd tests, agent tests with real git and a local server
#   make lint                     all lint targets
#   make all-tests                all test targets
#
# Tools: mise (https://mise.jdx.dev) installs each pinned tool on first use. GNU Make 3.81 (macOS's): no .ONESHELL.

SHELL := /bin/bash
.PHONY: fix resolve lint-lockfile lint-ios lint-prkit lint-worker lint-workflows build-ios test-unit-ios \
	test-integration-ios test-ui-ios test-ui-mac \
	test-unit-prkit test-integration-prkit test-ui-prkit test-unit-worker test-integration-worker lint all-tests

X := mise exec
ACTIONLINT  := $(X) actionlint@1.7.12 -- actionlint
SHELLCHECK  := $(X) shellcheck@0.11.0 -- shellcheck
GITLEAKS    := $(X) gitleaks@8.30.1 -- gitleaks dir --config .gitleaks.toml --no-banner --redact
SWIFTFORMAT := $(X) swiftformat@0.64.7 -- swiftformat
APPLE_LINT  := $(X) node@24 -- node scripts/apple-lint.mjs
SWIFTLINT   := $(APPLE_LINT) --check-swiftlint && $(X) swiftlint@0.65.1 -- swiftlint
XCODEGEN    := $(X) xcodegen@2.46.0 -- xcodegen
OXFMT       := npx --yes oxfmt@0.78.0
# worker/ has oxlint and its type-aware plugin as dev dependencies; agent/ has no dev dependencies, so it gets the same
# version from npx.
OXLINT_WORKER := npx --no-install oxlint
OXLINT        := npx --yes oxlint@1.93.0

# ---- Fix ------------------------------------------------------------------------------------------------------------

SWIFT_FILES := $(filter %.swift,$(FILES))
JS_FILES    := $(filter worker/% agent/%,$(filter %.ts %.tsx %.mts %.cts %.js %.mjs %.cjs,$(FILES)))

fix:
	$(if $(SWIFT_FILES),$(SWIFTFORMAT) --quiet $(SWIFT_FILES))
	$(if $(SWIFT_FILES),$(SWIFTLINT) --fix --quiet $(SWIFT_FILES))
	$(if $(JS_FILES),$(OXFMT) $(JS_FILES))
	$(if $(JS_FILES),$(OXLINT) --fix $(JS_FILES))
	$(if $(filter DESIGN.md,$(FILES)),$(MAKE) -C app design)

# ---- Lint -----------------------------------------------------------------------------------------------------------

# Each component's test pyramid (scripts/test_pyramid.py, test-layers.json): fails when a layer gets more tests than a
# lower one beyond the recorded baseline, and when an `RC-Escape:` fix commit lacks a lower-layer test (or, where the
# repo has a push selection, a change to it). $(1) is the component.
test-pyramid = python3 -I scripts/test_pyramid.py check --component $(1) && \
	python3 -I scripts/test_pyramid.py escapes --component $(1)
SCRIPT_TESTS = python3 -I -m unittest discover -s scripts -p 'test_test_*.py'

lint-ios:
	$(SWIFTFORMAT) app --lint
	$(SWIFTLINT) lint --strict --quiet app/PRHub app/PRHubCore app/PRHubTests app/PRHubUITests app/PRHubMacUITests \
		app/PRHubRenderingTests app/PRHubE2ETests app/PRHubPerformanceTests
	$(MAKE) -C app design-check
	$(APPLE_LINT)
	$(SHELLCHECK) app/ci_scripts/ci_post_clone.sh
	$(GITLEAKS) app
	$(GITLEAKS) DESIGN.md
	$(SCRIPT_TESTS)
	$(call test-pyramid,ios)

lint-prkit:
	$(SWIFTFORMAT) PRKit Package.swift --lint
	$(SWIFTLINT) lint --strict --quiet PRKit
	$(X) node@24 -- node --test scripts/swiftlint.test.mjs
	node app/Tools/design/type-check.mjs --scope prkit
	node --test app/Tools/design/type-check.test.mjs
	$(APPLE_LINT)
	$(GITLEAKS) PRKit
	$(call test-pyramid,prkit)

lint-worker:
	$(OXFMT) --check worker agent
	cd worker && $(OXLINT_WORKER) --deny-warnings
	cd worker && $(OXLINT_WORKER) --type-aware --type-check --deny-warnings src
	npm --prefix worker run typecheck:test
	cd agent && $(OXLINT) --deny-warnings
	$(SHELLCHECK) scripts/ask-trace.sh
	$(GITLEAKS) worker
	$(GITLEAKS) agent
	$(GITLEAKS) deploy/hosted
	$(call test-pyramid,worker)

lint-workflows:
	$(ACTIONLINT)
	$(SHELLCHECK) release/next-candidate.sh

lint: lint-ios lint-prkit lint-worker lint-workflows

# ---- The Xcode project ----------------------------------------------------------------------------------------------
# app/PRHub.xcodeproj is generated from app/project.yml and gitignored. app/Package.resolved, the app's package pins,
# goes where Xcode reads them, as Xcode Cloud's app/ci_scripts/ci_post_clone.sh does. Without it, Xcode writes the
# app's pins (PostHog too) into the root Package.resolved, which belongs to `swift test` on Package.swift.

XCODE_PINS := app/PRHub.xcodeproj/project.xcworkspace/xcshareddata/swiftpm
GENERATE_XCODE_PROJECT := $(XCODEGEN) generate --spec app/project.yml --quiet && mkdir -p $(XCODE_PINS) \
	&& cp app/Package.resolved $(XCODE_PINS)/Package.resolved
JOBS ?= 2
XCODEBUILD_ARGS := -project PRHub.xcodeproj -scheme PRHub -derivedDataPath build/DerivedData -jobs $(JOBS)
XCODEBUILD := cd app && xcodebuild $(XCODEBUILD_ARGS)

build-ios:
	$(GENERATE_XCODE_PROJECT)
	$(XCODEBUILD) build -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO
	$(XCODEBUILD) build -destination 'generic/platform=macOS' CODE_SIGNING_ALLOWED=NO

# After a kit's pin changed: the app's packages are resolved again. Then the root lockfile is resolved from nothing, so
# SwiftPM names the packages PRKit needs and writes the package's own originHash (it keeps the old one when only the pins
# change), takes the app's version of each, and must resolve with exactly those.
resolve:
	$(GENERATE_XCODE_PROJECT)
	cd app && xcodebuild -project PRHub.xcodeproj -scheme PRHub -resolvePackageDependencies
	cp $(XCODE_PINS)/Package.resolved app/Package.resolved
	rm -f Package.resolved
	swift package resolve
	python3 -I scripts/keep-app-versions.py app/Package.resolved Package.resolved
	swift package --force-resolved-versions resolve

# Fails unless the root lockfile has the originHash SwiftPM writes for Package.swift: --force-resolved-versions passes with
# a stale one. The folder is named after the manifest, so a lockfile already there was written for it.
lint-lockfile:
	@d=.build/lockfile-check/$$(shasum -a 256 Package.swift | cut -c1-16) && mkdir -p $$d && cp Package.swift $$d/ && \
	swift package --package-path $$d resolve && python3 -I scripts/same-origin-hash.py $$d/Package.resolved Package.resolved

# ---- Tests ----------------------------------------------------------------------------------------------------------

SWIFT_JOBS ?= 4

test-unit-ios:
	swift test -j $(SWIFT_JOBS) --filter PRHubUnitTests

test-integration-ios:
	swift test -j $(SWIFT_JOBS) --filter PRHubIntegrationTests

test-unit-prkit: lint-lockfile
	swift test -j $(SWIFT_JOBS) --filter PRKitUnitTests

test-integration-prkit:
	swift test -j $(SWIFT_JOBS) --filter PRKitIntegrationTests

test-unit-worker:
	npm --prefix worker run test:unit
	npm --prefix agent run test:unit

test-integration-worker:
	npm --prefix worker run test:integration
	npm --prefix agent run test:integration

# The Simulator: SIMULATOR=<udid> (CI creates one a job), or else the one named SIM_NAME.
SIM_NAME ?= iPhone 17
SIMULATOR ?=
COMMA := ,
SIM_DESTINATION = $(if $(SIMULATOR),id=$(SIMULATOR),platform=iOS Simulator$(COMMA)name=$(SIM_NAME))
# One test plan on that Simulator; its result bundle is app/build/results/<plan>.xcresult.
# Allow 10 minutes per case. A passing iPad test took 296.5 seconds and XCTest does not retry timeouts.
UI_TIMEOUTS = -test-timeouts-enabled YES -default-test-execution-time-allowance $(1) -maximum-test-execution-time-allowance $(1)
XCODEBUILD_TEST_ARGS = test -testPlan $(1) -destination '$(SIM_DESTINATION)' -resultBundlePath build/results/$(1).xcresult \
	$(call UI_TIMEOUTS,600)
XCODEBUILD_TEST = rm -rf app/build/results/$(1).xcresult && $(XCODEBUILD) $(XCODEBUILD_TEST_ARGS) -parallel-testing-enabled NO
# The same plan split by class across UI_WORKERS clones of that Simulator. A hosted Mac has 3 cores and 7 GB, so keep
# two. scripts/run_sim_ui.py shuts a job's own Simulator down while its clones run, and deletes the clones, their data
# and logs after a pass, a failure or a cancel, and any that an interrupted run left (docs/workflow.md, "Disk use").
UI_WORKERS ?= 2
XCODEBUILD_PARALLEL_TEST = rm -rf app/build/results/$(1).xcresult && cd app && python3 -I ../scripts/run_sim_ui.py \
	--source '$(if $(SIMULATOR),$(SIMULATOR),$(SIM_NAME))' $(if $(SIMULATOR),--shutdown-source) -- \
	xcodebuild $(XCODEBUILD_ARGS) $(XCODEBUILD_TEST_ARGS) -parallel-testing-enabled YES \
	-parallel-testing-worker-count $(UI_WORKERS)

# The UI layer: rendering that needs the app host (serial, never retried), then the screens and interactions only a
# running app shows on the same owned Simulator; a test that fails runs once more.
test-ui-ios:
	$(GENERATE_XCODE_PROJECT)
	$(call XCODEBUILD_TEST,PRHubRenderingTests)
	$(call XCODEBUILD_TEST,PRHubUITests) -retry-tests-on-failure -test-iterations 2

# The Mac app's own windows, which no Simulator shows. It controls the screen of the Mac it runs on: CI runs it on a
# hosted Mac (test-ui-mac.yml), and agents do not run it by hand on Jai's Macs (AGENTS.md). The app is signed to run on
# that Mac only: no team, no profile and no entitlements. A failed test can run once more. Keep the two-minute case
# allowance and stop the whole suite after 25 minutes so the 30-minute job can still upload diagnostics.
test-ui-mac:
	$(GENERATE_XCODE_PROJECT)
	rm -rf app/build/results/PRHubMacUITests.xcresult && cd app && python3 -I ../scripts/run_mac_ui.py xcodebuild $(XCODEBUILD_ARGS) test -testPlan PRHubMacUITests \
		-destination 'platform=macOS,arch=arm64' -resultBundlePath build/results/PRHubMacUITests.xcresult \
		-parallel-testing-enabled NO -retry-tests-on-failure -test-iterations 2 \
		$(call UI_TIMEOUTS,120) \
		CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER= CODE_SIGN_ENTITLEMENTS=

# Library rendering and native interactions have their own full-target plans and do not rerun the app's UI tests.
# Rendering stays serial; the interactions run on two clones (jai/prhub#208).
test-ui-prkit:
	$(GENERATE_XCODE_PROJECT)
	$(call XCODEBUILD_TEST,PRKitRenderingTests)
	$(call XCODEBUILD_PARALLEL_TEST,PRKitUITests) -retry-tests-on-failure -test-iterations 2

# Not test-ui-mac: it controls the screen of the Mac it runs on.
all-tests: test-unit-ios test-integration-ios test-ui-ios test-unit-prkit test-integration-prkit test-ui-prkit test-unit-worker \
	test-integration-worker
