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
            source_tests(self.directory, shared=()),
            {"PRKitFoldUITests/testFolding()", "PRKitNavigationUITests/testIssue162Approval()"},
        )

    def found(self, declaration: str, folder: str = "") -> set[str]:
        """The tests found in a file of its own that declares one method in a test class."""
        directory = self.directory / "sources" / folder
        directory.mkdir(parents=True, exist_ok=True)
        (directory / "PRKitCaseUITests.swift").write_text(
            f"final class PRKitCaseUITests: PRHubUITestCase {{\n    private var seen = 0\n    {declaration} {{}}\n}}\n"
        )
        return source_tests(self.directory / "sources", shared=())

    def test_issue208_a_nonisolated_test_is_found(self) -> None:
        self.assertEqual(self.found("nonisolated func testA()"), {"PRKitCaseUITests/testA()"})

    def test_issue208_a_public_test_is_found(self) -> None:
        self.assertEqual(self.found("public func testA()"), {"PRKitCaseUITests/testA()"})

    def test_issue208_a_final_test_is_found(self) -> None:
        self.assertEqual(self.found("final func testA()"), {"PRKitCaseUITests/testA()"})

    def test_issue208_an_open_test_is_found(self) -> None:
        self.assertEqual(self.found("open func testA()"), {"PRKitCaseUITests/testA()"})

    def test_issue208_a_test_with_an_attribute_that_takes_arguments_is_found(self) -> None:
        self.assertEqual(self.found("@available(iOS 18, *) func testA()"), {"PRKitCaseUITests/testA()"})

    def test_issue208_a_test_in_a_subfolder_is_found(self) -> None:
        self.assertEqual(self.found("func testA()", folder="Keyboard"), {"PRKitCaseUITests/testA()"})

    def test_issue208_a_test_in_the_shared_support_file_is_found(self) -> None:
        shared = self.directory / "UITestSupport.swift"
        shared.write_text("class PRHubUITestCase: XCTestCase {\n    func testShared() {}\n}\n")
        self.assertEqual(source_tests(self.directory / "none", shared=(shared,)), {"PRHubUITestCase/testShared()"})

    def test_issue208_private_fileprivate_static_and_class_methods_are_not_tests(self) -> None:
        for modifier in ("private", "fileprivate", "static", "class", "private nonisolated"):
            with self.subTest(modifier=modifier):
                self.assertEqual(self.found(f"{modifier} func testA()"), set())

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

    def test_issue208_a_simulator_that_is_neither_an_iphone_nor_an_ipad_fails(self) -> None:
        for kind in ("com.apple.CoreSimulator.SimDeviceType.Apple-Vision-Pro", "", None):
            with self.subTest(kind=kind):
                device = {"udid": "U", "name": "odd", "isAvailable": True}
                if kind is not None:
                    device["deviceTypeIdentifier"] = kind
                with self.assertRaisesRegex(LookupError, "neither an iPhone nor an iPad"):
                    plan_for("U", {"devices": {"iOS": [device]}})


if __name__ == "__main__":
    unittest.main()
