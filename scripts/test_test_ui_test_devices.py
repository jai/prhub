from __future__ import annotations

import json
import tempfile
import unittest
from pathlib import Path

from ui_test_devices import IPAD_PLAN, IPHONE_PLAN, check, plan_for, source_tests

SOURCE = """import XCTest

@MainActor
final class PRKitFoldUITests: PRHubUITestCase {
    func testFolding() {
        helper()
    }

    private func testLookalikeHelper() {}
    func testWithArgument(_ value: Int) {}
}

extension PRKitNavigationUITests {
    func testIssue162Approval() throws {}
}
"""


def write_plan(directory: Path, name: str, tests: list[str]) -> None:
    target = {"target": {"name": "PRKitUITests"}}
    if tests:
        target["selectedTests"] = tests
    (directory / f"{name}.xctestplan").write_text(json.dumps({"testTargets": [target], "version": 1}))


class UITestDevicesTests(unittest.TestCase):
    def setUp(self) -> None:
        self.directory = Path(self.enterTemporaryDirectory())
        (self.directory / "PRKitFoldUITests.swift").write_text(SOURCE)

    def enterTemporaryDirectory(self) -> str:
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        return temporary.name

    def test_issue208_the_tests_are_what_xctest_runs_with_their_class(self) -> None:
        self.assertEqual(
            source_tests(self.directory),
            {"PRKitFoldUITests/testFolding()", "PRKitNavigationUITests/testIssue162Approval()"},
        )

    def test_issue208_a_test_each_plan_or_both_lists_passes(self) -> None:
        write_plan(self.directory, IPHONE_PLAN, ["PRKitFoldUITests/testFolding()"])
        write_plan(self.directory, IPAD_PLAN, ["PRKitFoldUITests/testFolding()", "PRKitNavigationUITests/testIssue162Approval()"])
        self.assertEqual(check(self.directory, self.directory), [])

    def test_issue208_a_new_test_no_plan_lists_fails(self) -> None:
        write_plan(self.directory, IPHONE_PLAN, ["PRKitFoldUITests/testFolding()"])
        write_plan(self.directory, IPAD_PLAN, ["PRKitFoldUITests/testFolding()"])
        problems = check(self.directory, self.directory)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("PRKitNavigationUITests/testIssue162Approval(): no plan lists it", problems[0])

    def test_issue208_a_listed_test_that_is_gone_fails(self) -> None:
        tests = ["PRKitFoldUITests/testFolding()", "PRKitNavigationUITests/testIssue162Approval()"]
        write_plan(self.directory, IPHONE_PLAN, [*tests, "PRKitFoldUITests/testRenamed()"])
        write_plan(self.directory, IPAD_PLAN, tests)
        self.assertEqual(
            check(self.directory, self.directory),
            [f"PRKitFoldUITests/testRenamed(): {IPHONE_PLAN}.xctestplan lists it, but no such test exists"],
        )

    def test_issue208_a_plan_that_selects_nothing_fails_because_it_would_run_everything(self) -> None:
        tests = ["PRKitFoldUITests/testFolding()", "PRKitNavigationUITests/testIssue162Approval()"]
        write_plan(self.directory, IPHONE_PLAN, tests)
        write_plan(self.directory, IPAD_PLAN, [])
        self.assertEqual(
            check(self.directory, self.directory),
            [f"{IPAD_PLAN}.xctestplan selects no tests: list the iPad's tests in selectedTests"],
        )

    def test_issue208_a_missing_plan_fails(self) -> None:
        write_plan(self.directory, IPHONE_PLAN, ["PRKitFoldUITests/testFolding()"])
        self.assertEqual(
            check(self.directory, self.directory),
            [f"{IPAD_PLAN}.xctestplan is missing: it lists the iPad's UI tests"],
        )

    def test_issue208_an_ipad_simulator_runs_the_ipad_plan_by_udid_or_name(self) -> None:
        listing = {
            "devices": {
                "com.apple.CoreSimulator.SimRuntime.iOS-27-0": [
                    {
                        "udid": "09D1618C-D52D-4A2C-AED9-7256F4CC0EC6",
                        "name": "prkit-ui-1-1-1",
                        "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5-12GB",
                        "isAvailable": True,
                    },
                    {
                        "udid": "5B0E0F55-1B9E-4F3A-9C55-3C1D2B7A9E01",
                        "name": "iPhone 17",
                        "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-17",
                        "isAvailable": True,
                    },
                ]
            }
        }
        self.assertEqual(plan_for("09D1618C-D52D-4A2C-AED9-7256F4CC0EC6", listing), IPAD_PLAN)
        self.assertEqual(plan_for("prkit-ui-1-1-1", listing), IPAD_PLAN)
        self.assertEqual(plan_for("iPhone 17", listing), IPHONE_PLAN)
        with self.assertRaises(LookupError):
            plan_for("iPad Air 11-inch (M3)", listing)


if __name__ == "__main__":
    unittest.main()
