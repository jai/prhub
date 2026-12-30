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
#   make test-ui-prkit            PRKit rendering, then native interactions, on one Simulator (SIMULATOR or SIM_NAME)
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
	$(SCRIPT_TESTS)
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
XCODEBUILD := cd app && xcodebuild -project PRHub.xcodeproj -scheme PRHub -derivedDataPath build/DerivedData -jobs $(JOBS)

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

# Check each plan separately. A successful runner can still have selected no tests.
# Use fresh reports so a previous run cannot satisfy the floor. SwiftPM writes a
# second file for Swift Testing when XCTest is also enabled.
check-count = python3 -I scripts/check_test_count.py
swift-tests = report=$$(mktemp -d) && trap 'rm -rf "$$report"' EXIT && \
	swift test -j $(SWIFT_JOBS) --filter $(1) --xunit-output "$$report/results.xml" && \
	$(check-count) $(2) "$$report"/*.xml
vitest = report=$$(mktemp -d) && trap 'rm -rf "$$report"' EXIT && \
	npm --prefix $(1) run test:$(2) -- --reporter=default --reporter=junit --outputFile.junit="$$report/results.xml" && \
	$(check-count) $(3) "$$report/results.xml"

test-unit-ios:
	$(call swift-tests,PRHubUnitTests,200)

test-integration-ios:
	$(call swift-tests,PRHubIntegrationTests,30)

test-unit-prkit: lint-lockfile
	$(call swift-tests,PRKitUnitTests,550)

test-integration-prkit:
	$(call swift-tests,PRKitIntegrationTests,140)

test-unit-worker:
	$(call vitest,worker,unit,500)
	$(call vitest,agent,unit,40)

test-integration-worker:
	$(call vitest,worker,integration,90)
	$(call vitest,agent,integration,10)

# The Simulator: SIMULATOR=<udid> (CI creates one a job), or else the one named SIM_NAME.
SIM_NAME ?= iPhone 17
SIMULATOR ?=
COMMA := ,
SIM_DESTINATION = $(if $(SIMULATOR),id=$(SIMULATOR),platform=iOS Simulator$(COMMA)name=$(SIM_NAME))
# One test plan on that Simulator; its result bundle is app/build/results/<plan>.xcresult.
XCODEBUILD_TEST = rm -rf app/build/results/$(1).xcresult && $(XCODEBUILD) test -testPlan $(1) \
	-destination '$(SIM_DESTINATION)' -resultBundlePath build/results/$(1).xcresult -parallel-testing-enabled NO

# The UI layer: rendering that needs the app host (serial, never retried), then the screens and interactions only a
# running app shows on the same owned Simulator; a test that fails runs once more.
test-ui-ios:
	$(GENERATE_XCODE_PROJECT)
	$(call XCODEBUILD_TEST,PRHubRenderingTests)
	$(check-count) 3 app/build/results/PRHubRenderingTests.xcresult
	$(call XCODEBUILD_TEST,PRHubUITests) -retry-tests-on-failure -test-iterations 2
	$(check-count) 20 app/build/results/PRHubUITests.xcresult

# The Mac app's own windows, which no Simulator shows. It controls the screen of the Mac it runs on: CI runs it on a
# hosted Mac (test-ui-mac.yml), and agents do not run it by hand on Jai's Macs (AGENTS.md). The app is signed to run on
# that Mac only: no team, no profile and no entitlements. A test that fails runs once more. A test that hangs is stopped
# and failed after 2 minutes (the longest takes 25 seconds): an assertion that fails in an async test with
# continueAfterFailure off never returns, which held a run for its whole hour (2026-11-25).
test-ui-mac:
	$(GENERATE_XCODE_PROJECT)
	rm -rf app/build/results/PRHubMacUITests.xcresult && $(XCODEBUILD) test -testPlan PRHubMacUITests \
		-destination 'platform=macOS,arch=arm64' -resultBundlePath build/results/PRHubMacUITests.xcresult \
		-parallel-testing-enabled NO -retry-tests-on-failure -test-iterations 2 \
		-test-timeouts-enabled YES -default-test-execution-time-allowance 120 -maximum-test-execution-time-allowance 120 \
		CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER= CODE_SIGN_ENTITLEMENTS=
	$(check-count) 30 app/build/results/PRHubMacUITests.xcresult

# Library rendering and native interactions have their own full-target plans and do not rerun the app's UI tests.
test-ui-prkit:
	$(GENERATE_XCODE_PROJECT)
	$(call XCODEBUILD_TEST,PRKitRenderingTests)
	$(check-count) 120 app/build/results/PRKitRenderingTests.xcresult
	$(call XCODEBUILD_TEST,PRKitUITests) -retry-tests-on-failure -test-iterations 2
	$(check-count) 50 app/build/results/PRKitUITests.xcresult

# Not test-ui-mac: it controls the screen of the Mac it runs on.
all-tests: test-unit-ios test-integration-ios test-ui-ios test-unit-prkit test-integration-prkit test-ui-prkit test-unit-worker \
	test-integration-worker
