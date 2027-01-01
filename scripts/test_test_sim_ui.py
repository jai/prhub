from __future__ import annotations

import json
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
from pathlib import Path
from unittest.mock import patch

import run_sim_ui
from run_sim_ui import main

SOURCE = "5A1E0000-0000-4000-8000-000000000001"
SOURCE_NAME = "prkit-ui-53059039308-2-1"


class FakeSimctl:
    """simctl over a JSON file, so the command under test (a real child process) can boot clones as xcodebuild does."""

    def __init__(self, directory: Path, default: list[dict], xctest: list[dict]) -> None:
        self.state = directory / "devices.json"
        self.state.write_text(json.dumps({"default": default, "xctest": xctest}))
        self.calls: list[tuple[str, ...]] = []

    def load(self) -> dict:
        return json.loads(self.state.read_text())

    def __call__(self, *arguments: str, device_set: Path | None = None) -> subprocess.CompletedProcess[str]:
        key = "default" if device_set is None else "xctest"
        self.calls.append((key, *arguments))
        state = self.load()
        if arguments[:1] == ("list",):
            out = json.dumps({"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-27-0": state[key]}})
            return subprocess.CompletedProcess(arguments, 0, out, "")
        udid = arguments[1]
        if arguments[0] == "shutdown":
            for device in state[key]:
                if device["udid"] == udid:
                    device["state"] = "Shutdown"
        elif arguments[0] == "delete":
            state[key] = [device for device in state[key] if device["udid"] != udid]
        self.state.write_text(json.dumps(state))
        return subprocess.CompletedProcess(arguments, 0, "", "")

    def boot_clones(self, count: int, then: str) -> list[str]:
        """A child command that boots `count` clones of the source in the XCTest set, then runs `then`."""
        clones = [
            {"udid": f"C10E0000-0000-4000-8000-00000000000{n}", "name": f"Clone {n} of {SOURCE_NAME}", "state": "Booted"}
            for n in range(1, count + 1)
        ]
        script = (
            "import json, os, signal, sys, time\n"
            f"path = {str(self.state)!r}\n"
            "state = json.load(open(path))\n"
            f"state['xctest'] += {clones!r}\n"
            "json.dump(state, open(path, 'w'))\n"
            f"{then}\n"
        )
        return [sys.executable, "-c", script]


def device(udid: str, name: str, state: str = "Shutdown") -> dict:
    return {"udid": udid, "name": name, "state": state}


class CloneCleanupTests(unittest.TestCase):
    def setUp(self) -> None:
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.directory = Path(temporary.name)
        xctest = self.directory / "XCTestDevices"
        xctest.mkdir()
        self.logs = self.directory / "Logs"
        self.logs.mkdir()
        for context in (
            patch.multiple(run_sim_ui, XCTEST_SET=xctest, LOGS=self.logs),
            redirect_stdout(StringIO()),
            redirect_stderr(StringIO()),
        ):
            context.__enter__()
            self.addCleanup(context.__exit__, None, None, None)

    def fake(self, xctest: list[dict] | None = None) -> FakeSimctl:
        source = device(SOURCE, SOURCE_NAME, "Booted")
        other = device("0BE20000-0000-4000-8000-000000000002", "iPad Pro 13-inch (M5)", "Booted")
        return FakeSimctl(self.directory, [source, other], xctest or [])

    def test_issue208_a_failed_parallel_run_deletes_its_clones_and_their_logs(self) -> None:
        simctl = self.fake()
        for n in (1, 2):
            (self.logs / f"C10E0000-0000-4000-8000-00000000000{n}").mkdir()
        status = main(SOURCE, simctl.boot_clones(2, "raise SystemExit(65)"), shutdown_source=True, run=simctl)
        self.assertEqual(status, 65)
        self.assertEqual(simctl.load()["xctest"], [])
        self.assertEqual(list(self.logs.iterdir()), [])

    def test_issue208_a_passing_parallel_run_deletes_its_clones(self) -> None:
        simctl = self.fake()
        self.assertEqual(main(SOURCE, simctl.boot_clones(2, "pass"), run=simctl), 0)
        self.assertEqual(simctl.load()["xctest"], [])

    def test_issue208_a_cancelled_run_passes_the_signal_on_and_still_deletes_its_clones(self) -> None:
        simctl = self.fake()
        # The runner cancels the job: the wrapper gets SIGTERM while xcodebuild is still testing on its clones.
        then = "os.kill(os.getppid(), signal.SIGTERM); time.sleep(30)"
        status = main(SOURCE, simctl.boot_clones(2, then), run=simctl)
        self.assertEqual(status, -15)
        self.assertEqual(simctl.load()["xctest"], [])

    def test_issue208_stale_clones_go_first_and_another_runs_live_clones_stay(self) -> None:
        stale = device("57A1E000-0000-4000-8000-000000000001", f"Clone 1 of {SOURCE_NAME}")
        live = device("11FE0000-0000-4000-8000-000000000003", f"Clone 3 of {SOURCE_NAME}", "Booted")
        unrelated = device("0DD00000-0000-4000-8000-000000000004", "Clone 1 of iPhone 17")
        simctl = self.fake([stale, live, unrelated])
        self.assertEqual(main(SOURCE, [sys.executable, "-c", "pass"], run=simctl), 0)
        self.assertEqual(simctl.load()["xctest"], [live, unrelated])

    def test_issue208_the_source_is_shut_down_so_only_the_clones_use_memory(self) -> None:
        simctl = self.fake()
        self.assertEqual(main(SOURCE, [sys.executable, "-c", "pass"], shutdown_source=True, run=simctl), 0)
        states = {d["udid"]: d["state"] for d in simctl.load()["default"]}
        self.assertEqual(states[SOURCE], "Shutdown")
        self.assertEqual(states["0BE20000-0000-4000-8000-000000000002"], "Booted")

    def test_issue208_a_simulator_name_is_never_shut_down(self) -> None:
        # Local runs name a Simulator (SIM_NAME) that may be a person's own; only a job's UDID is shut down.
        simctl = self.fake()
        self.assertEqual(main("iPad Pro 13-inch (M5)", [sys.executable, "-c", "pass"], True, run=simctl), 0)
        self.assertNotIn("shutdown", [call[1] for call in simctl.calls])


if __name__ == "__main__":
    unittest.main()
