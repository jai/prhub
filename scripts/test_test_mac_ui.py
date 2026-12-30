import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from run_mac_ui import HOST_STALL, LaunchMonitor, main


class LaunchMonitorTests(unittest.TestCase):
    def test_issue205_two_startup_timeouts_stop_the_suite(self) -> None:
        # Consecutive startup timeouts from hosted run 50156868242. Keep the child
        # alive after the second timeout, as xcodebuild would be for the next case.
        events = """Test Case '-[PRHubMacUITests.PRHubMacHandednessUITests testHandednessDiffPanelNextPRAndTriageBarAbsenceOnMac]' started (Iteration 1 of 2).
Test Case '-[PRHubMacUITests.PRHubMacHandednessUITests testHandednessDiffPanelNextPRAndTriageBarAbsenceOnMac]' exceeded execution time allowance of 2 minutes.
Test Case '-[PRHubMacUITests.PRHubMacKeyLineDraftUITests testAKeyLinesWordsAreAddedToTheReviewFromItsNote]' started (Iteration 1 of 2).
Test Case '-[PRHubMacUITests.PRHubMacKeyLineDraftUITests testAKeyLinesWordsAreAddedToTheReviewFromItsNote]' exceeded execution time allowance of 2 minutes."""
        child = f"import time; print({events!r}, flush=True); time.sleep(8)"
        with tempfile.TemporaryDirectory() as directory, patch("run_mac_ui.capture"):
            results = Path(directory)
            self.assertEqual(main([sys.executable, "-c", child], results), 1)
            self.assertEqual((results / "host-stall.txt").read_text().strip(), HOST_STALL)

    def test_issue205_a_launched_fixture_breaks_the_streak(self) -> None:
        monitor = LaunchMonitor()
        for case in ("testFirst", "testClick", "testNext"):
            self.assertFalse(monitor.observe(f"Test Case '-[PRHubMacUITests.A {case}]' started."))
            if case == "testClick":
                self.assertFalse(monitor.observe("PRHub UI fixture launched"))
            self.assertFalse(monitor.observe(f"Test Case '-[PRHubMacUITests.A {case}]' exceeded execution time allowance of 1 minute."))

    def test_issue205_a_retry_is_not_a_second_test(self) -> None:
        monitor = LaunchMonitor()
        for iteration in (1, 2):
            self.assertFalse(monitor.observe(f"Test Case '-[PRHubMacUITests.A testFirst]' started (Iteration {iteration} of 2)."))
            self.assertFalse(monitor.observe("Test Case '-[PRHubMacUITests.A testFirst]' exceeded execution time allowance of 1 minute."))

    def test_issue205_two_explicit_launch_failures_stop_the_suite(self) -> None:
        monitor = LaunchMonitor()
        for case in ("testFirst", "testNext"):
            self.assertFalse(monitor.observe(f"Test Case '-[PRHubMacUITests.A {case}]' started."))
            self.assertFalse(monitor.observe("Failed to launch com.jaigovindani.prreview"))
            self.assertEqual(
                monitor.observe(f"Test Case '-[PRHubMacUITests.A {case}]' failed (3.000 seconds)."),
                case == "testNext",
            )
