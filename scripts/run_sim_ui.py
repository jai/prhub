"""Run a Simulator UI plan in parallel on clones of one Simulator, and always delete the clones.

xcodebuild's parallel testing boots one clone of the destination per worker, named "Clone <n> of <name>", in the
XCTest device set. It deletes them when it finishes, but not when the job is cancelled or times out. This wrapper:

1. deletes clones of the source that are shut down (left by an earlier interrupted run);
2. shuts the source Simulator down when it is ours (--shutdown-source), so the Mac holds only the clones in memory;
3. runs the command, passing SIGINT and SIGTERM on to it;
4. deletes every clone of the source that appeared during the run, with its data and logs, then exits with the
   command's status.

Clones that were already booted at the start belong to another run and are left alone.
"""

from __future__ import annotations

import argparse
import json
import re
import shutil
import signal
import subprocess
import sys
from collections.abc import Callable
from pathlib import Path

XCRUN = "/usr/bin/xcrun"
HOME = Path.home()
XCTEST_SET = HOME / "Library/Developer/XCTestDevices"
LOGS = HOME / "Library/Logs/CoreSimulator"
LIVE = {"Booted", "Booting", "Creating"}

Simctl = Callable[..., subprocess.CompletedProcess[str]]


def simctl(*arguments: str, device_set: Path | None = None) -> subprocess.CompletedProcess[str]:
    command = [XCRUN, "simctl"] + (["--set", str(device_set)] if device_set else []) + list(arguments)
    return subprocess.run(command, capture_output=True, text=True, timeout=120, check=False)


def devices(run: Simctl, device_set: Path | None) -> list[dict]:
    if device_set is not None and not device_set.is_dir():
        return []
    listed = run("list", "devices", "-j", device_set=device_set)
    if listed.returncode:
        print(f"simctl list failed: {listed.stderr.strip()}", file=sys.stderr)
        return []
    return [device for runtime in json.loads(listed.stdout)["devices"].values() for device in runtime]


def source_name(run: Simctl, source: str) -> str:
    """The Simulator's name when source is one of its UDIDs, else source itself (a SIM_NAME)."""
    for device in devices(run, None):
        if device["udid"] == source:
            return device["name"]
    return source


def clones(run: Simctl, name: str) -> list[tuple[Path | None, dict]]:
    pattern = re.compile(rf"Clone \d+ of {re.escape(name)}")
    return [
        (device_set, device)
        for device_set in (XCTEST_SET, None)
        for device in devices(run, device_set)
        if pattern.fullmatch(device["name"])
    ]


def delete(run: Simctl, device_set: Path | None, device: dict) -> None:
    udid = device["udid"]
    if device.get("state") != "Shutdown":
        run("shutdown", udid, device_set=device_set)
    deleted = run("delete", udid, device_set=device_set)
    if deleted.returncode:
        print(f"Could not delete {device['name']} ({udid}): {deleted.stderr.strip()}", file=sys.stderr)
        return
    shutil.rmtree(LOGS / udid, ignore_errors=True)
    print(f"Deleted {device['name']} ({udid}) and its logs", flush=True)


def main(
    source: str,
    command: list[str],
    shutdown_source: bool = False,
    run: Simctl = simctl,
) -> int:
    name = source_name(run, source)
    others = set()
    for device_set, device in clones(run, name):
        if device.get("state") in LIVE:
            others.add(device["udid"])
        else:
            delete(run, device_set, device)
    if shutdown_source and name != source:
        run("shutdown", source)

    with subprocess.Popen(command) as child:
        forward = lambda number, _frame: child.send_signal(number)  # noqa: E731
        previous = {number: signal.signal(number, forward) for number in (signal.SIGINT, signal.SIGTERM)}
        try:
            status = child.wait()
        finally:
            if child.poll() is None:
                child.terminate()
                child.wait()
            for number, handler in previous.items():
                signal.signal(number, handler)
            for device_set, device in clones(run, name):
                if device["udid"] not in others:
                    delete(run, device_set, device)
    return status


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--source", required=True, help="the destination Simulator's UDID, or its name")
    parser.add_argument("--shutdown-source", action="store_true", help="shut the source down first (a UDID only)")
    parser.add_argument("command", nargs=argparse.REMAINDER, help="-- then the xcodebuild command")
    options = parser.parse_args()
    arguments = options.command[1:] if options.command[:1] == ["--"] else options.command
    if not arguments:
        parser.error("give the command after --")
    raise SystemExit(main(options.source, arguments, options.shutdown_source))
