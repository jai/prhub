"""Which device runs each PRKit UI test (jai/prhub#208).

`make test-ui-prkit` runs the PRKitUITests plan on an iPhone and the PRKitUITests-iPad plan on an iPad. Each plan lists
its tests (`selectedTests`): a test in both runs on both, and one in neither would never run. The iPad runs what
differs by size class or layout (split view, sidebar, pointer, handedness, iPad-only screens); flows that look and act
the same on any screen run on the iPhone only. A test that types or shows the keyboard runs on both (the composer opens
focused, so opening it counts), unless it skips on one device: the iPad's hardware-keyboard flap happens only there
(testIssue200PasteInsideWord stalled on an iPad 2 runs in 20 and on an iPhone in none).

  check             fails on a UI test that no plan lists, and on a listed test that no longer exists (make lint-prkit)
  plan <simulator>  prints the plan for a Simulator, a UDID or a name, from `xcrun simctl list devices -j` on stdin
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCES = ROOT / "PRKit/Tests/PRKitUITests"
IPHONE_PLAN = "PRKitUITests"
IPAD_PLAN = "PRKitUITests-iPad"
PLANS = {IPHONE_PLAN: "iPhone", IPAD_PLAN: "iPad"}

# A type at the top level, then the test methods XCTest runs: `func test…()` with no arguments and not private.
TYPE = re.compile(r"^(?:@\w+\s+)*(?:(?:final|public|internal)\s+)*(?:class|extension)\s+(\w+)", re.M)
TEST = re.compile(r"^    (?:@\w+\s+)*(?:override\s+)?func\s+(test\w*)\s*\(\s*\)", re.M)


def source_tests(sources: Path = SOURCES) -> set[str]:
    """Every UI test in the sources, as `Class/test()`, the form a test plan uses."""
    found = set()
    for path in sorted(sources.glob("*.swift")):
        text = path.read_text()
        types = [(match.start(), match.group(1)) for match in TYPE.finditer(text)]
        for match in TEST.finditer(text):
            owner = [name for start, name in types if start < match.start()]
            if owner:
                found.add(f"{owner[-1]}/{match.group(1)}()")
    return found


def plan_tests(plan: Path) -> set[str]:
    """The tests a plan selects. A plan that selects none would run every test: that is not a device's list."""
    targets = json.loads(plan.read_text()).get("testTargets", [])
    return {test for target in targets for test in target.get("selectedTests", [])}


def check(sources: Path = SOURCES, plans: Path = ROOT / "app") -> list[str]:
    """What is wrong with the two lists, one line each; none when every UI test runs on a device it declares."""
    tests = source_tests(sources)
    missing = [name for name in PLANS if not (plans / f"{name}.xctestplan").exists()]
    if missing:
        return [f"{name}.xctestplan is missing: it lists the {PLANS[name]}'s UI tests" for name in missing]
    listed = {name: plan_tests(plans / f"{name}.xctestplan") for name in PLANS}
    problems = [
        f"{test}: no plan lists it. Add it to {IPHONE_PLAN}.xctestplan (iPhone), {IPAD_PLAN}.xctestplan (iPad) or both"
        for test in sorted(tests - set().union(*listed.values()))
    ]
    for name, selected in listed.items():
        if not selected:
            problems.append(f"{name}.xctestplan selects no tests: list the {PLANS[name]}'s tests in selectedTests")
        problems += [f"{test}: {name}.xctestplan lists it, but no such test exists" for test in sorted(selected - tests)]
    return problems


def plan_for(simulator: str, listing: dict) -> str:
    """The plan for a Simulator by UDID or name; an iPad's device type runs the iPad plan."""
    for devices in listing.get("devices", {}).values():
        for device in devices:
            if simulator in (device.get("udid"), device.get("name")) and device.get("isAvailable", True):
                kind = device.get("deviceTypeIdentifier", "")
                return IPAD_PLAN if ".iPad" in kind else IPHONE_PLAN
    raise LookupError(f"no available Simulator is {simulator!r}")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("check")
    plan = commands.add_parser("plan")
    plan.add_argument("simulator")
    args = parser.parse_args(argv)
    if args.command == "plan":
        try:
            print(plan_for(args.simulator, json.load(sys.stdin)))
        except (LookupError, json.JSONDecodeError) as error:
            print(f"ui_test_devices: {error}", file=sys.stderr)
            return 1
        return 0
    problems = check()
    for problem in problems:
        print(f"ui_test_devices: {problem}", file=sys.stderr)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
