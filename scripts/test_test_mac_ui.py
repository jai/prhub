import io
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch

from run_mac_ui import HOST_STALL, LaunchMonitor, main


class LaunchMonitorTests(unittest.TestCase):
    def capture_tools(self, directory: Path):
        # Exercise real file creation and subprocess I/O without touching the host desktop.
        screen = directory / "screen"
        screen.write_text('#!/bin/sh\nprintf screen > "$2"\n')
        log = directory / "log"
        log.write_text("#!/bin/sh\nprintf 'system log'\n")
        screen.chmod(0o700)
        log.chmod(0o700)
        return patch.multiple("run_mac_ui", SCREENSHOT=str(screen), LOG=str(log))

    def test_issue205_normal_exit_status_passes_through(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            results = Path(directory)
            for status in (0, 65):
                with self.subTest(status=status):
                    command = [sys.executable, "-c", f"raise SystemExit({status})"]
                    self.assertEqual(main(command, results), status)
                    self.assertFalse((results / "host-stall.txt").exists())

    def test_issue205_assertion_failure_breaks_the_streak(self) -> None:
        monitor = LaunchMonitor()
        for case in ("testFirst", "testAssertion", "testNext"):
            prefix = f"Test Case '-[PRHubMacUITests.A {case}]'"
            self.assertFalse(monitor.observe(prefix + " started."))
            if case == "testAssertion":
                self.assertFalse(monitor.observe("XCTAssertTrue failed"))
                self.assertFalse(monitor.observe(prefix + " failed (1.0 seconds)."))
            else:
                self.assertFalse(monitor.observe(prefix + " exceeded execution time allowance of 2 minutes."))

    def test_issue205_termination_failure_during_startup_counts(self) -> None:
        monitor = LaunchMonitor()
        for case in ("testFirst", "testNext"):
            prefix = f"Test Case '-[PRHubMacUITests.A {case}]'"
            self.assertFalse(monitor.observe(prefix + " started."))
            self.assertFalse(monitor.observe("Failed to terminate the previous instance"))
            self.assertEqual(monitor.observe(prefix + " failed (1.0 seconds)."), case == "testNext")

    def test_issue205_silent_runner_hits_wall_clock_budget_and_keeps_output(self) -> None:
        child = """
import signal, sys, time
def finish(*args):
    print("Result bundle saved", flush=True)
    sys.exit(0)
signal.signal(signal.SIGINT, finish)
print("PRHub UI fixture launched", flush=True)
time.sleep(8)
"""
        with tempfile.TemporaryDirectory() as directory, self.capture_tools(Path(directory)):
            results = Path(directory)
            output = io.StringIO()
            with redirect_stdout(output):
                status = main([sys.executable, "-c", child], results, budget_seconds=1)
            self.assertEqual(status, 1)
            self.assertIn("Result bundle saved", output.getvalue())
            self.assertEqual((results / "time-budget.png").read_text(), "screen")
            self.assertEqual((results / "time-budget.log").read_text(), "system log")
            self.assertFalse((results / "host-stall.txt").exists())

    def test_issue205_two_startup_timeouts_stop_the_suite(self) -> None:
        # Consecutive startup timeouts from hosted run 50156868242. Keep the child
        # alive after the second timeout, as xcodebuild would be for the next case.
        events = """Test Case '-[PRHubMacUITests.PRHubMacHandednessUITests testHandednessDiffPanelNextPRAndTriageBarAbsenceOnMac]' started (Iteration 1 of 2).
Test Case '-[PRHubMacUITests.PRHubMacHandednessUITests testHandednessDiffPanelNextPRAndTriageBarAbsenceOnMac]' exceeded execution time allowance of 2 minutes.
Test Case '-[PRHubMacUITests.PRHubMacKeyLineDraftUITests testAKeyLinesWordsAreAddedToTheReviewFromItsNote]' started (Iteration 1 of 2).
Test Case '-[PRHubMacUITests.PRHubMacKeyLineDraftUITests testAKeyLinesWordsAreAddedToTheReviewFromItsNote]' exceeded execution time allowance of 2 minutes."""
        child = f"import time; print({events!r}, flush=True); time.sleep(8)"
        with tempfile.TemporaryDirectory() as directory, self.capture_tools(Path(directory)):
            results = Path(directory)
            self.assertEqual(main([sys.executable, "-c", child], results), 1)
            self.assertEqual((results / "host-stall.txt").read_text().strip(), HOST_STALL)
            self.assertEqual((results / "host-stall.png").read_text(), "screen")
            self.assertEqual((results / "host-stall.log").read_text(), "system log")

    def test_issue205_a_launched_fixture_breaks_the_streak(self) -> None:
        monitor = LaunchMonitor()
        for case in ("testFirst", "testClick", "testNext"):
            self.assertFalse(monitor.observe(f"Test Case '-[PRHubMacUITests.A {case}]' started."))
            if case == "testClick":
                self.assertFalse(monitor.observe("PRHub UI fixture launched"))
            self.assertFalse(monitor.observe(f"Test Case '-[PRHubMacUITests.A {case}]' exceeded execution time allowance of 2 minutes."))

    def test_issue205_a_retry_is_not_a_second_test(self) -> None:
        monitor = LaunchMonitor()
        for iteration in (1, 2):
            self.assertFalse(monitor.observe(f"Test Case '-[PRHubMacUITests.A testFirst]' started (Iteration {iteration} of 2)."))
            self.assertFalse(monitor.observe("Test Case '-[PRHubMacUITests.A testFirst]' exceeded execution time allowance of 2 minutes."))

    def test_issue205_two_explicit_launch_failures_stop_the_suite(self) -> None:
        monitor = LaunchMonitor()
        for case in ("testFirst", "testNext"):
            self.assertFalse(monitor.observe(f"Test Case '-[PRHubMacUITests.A {case}]' started."))
            self.assertFalse(monitor.observe("Failed to launch com.jaigovindani.prreview"))
            self.assertEqual(
                monitor.observe(f"Test Case '-[PRHubMacUITests.A {case}]' failed (3.000 seconds)."),
                case == "testNext",
            )
