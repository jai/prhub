"""Bound the Mac UI suite and preserve diagnostics if fixture launches stall."""

import re
import select
import signal
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HOST_STALL = "host stall: UI tests can no longer launch"
TIME_BUDGET = "Mac UI suite exceeded its 25-minute wall-clock budget"
SCREENSHOT = "/usr/sbin/screencapture"
LOG = "/usr/bin/log"
STARTUP_FAILURE = re.compile(r"\b(?:failed|unable) to (?:launch|terminate)\b", re.IGNORECASE)
CASE = re.compile(r"^Test Case '-\[(PRHubMacUITests\.\w+ test\w+)\]' (.+)")


class LaunchMonitor:
    """Follow XCTest case events across runner restarts, including timeouts before setUp."""

    def __init__(self) -> None:
        self.starting: str | None = None
        self.previous_failure: str | None = None
        self.startup_failed = False

    def observe(self, line: str) -> bool:
        if line.strip() == "PRHub UI fixture launched":
            self.starting = None
            self.previous_failure = None
        if self.starting and STARTUP_FAILURE.search(line):
            self.startup_failed = True

        case = CASE.match(line)
        if not case:
            return False
        name, event = case.groups()
        if event.startswith("started"):
            self.starting = name
            self.startup_failed = False
            return False
        if self.starting != name:
            return False
        self.starting = None
        if event.startswith("exceeded execution time allowance") or (
            event.startswith("failed") and self.startup_failed
        ):
            if self.previous_failure and self.previous_failure != name:
                return True
            self.previous_failure = name
        else:
            self.previous_failure = None
        return False


def capture(command: list[str], destination: Path) -> None:
    # A stalled desktop can also block screen capture. Keep both attempts bounded.
    try:
        with destination.open("wb") as output:
            status = subprocess.run(command, stdout=output, timeout=45).returncode
        if status:
            print(f"{command[0]} exited {status}", file=sys.stderr)
    except (OSError, subprocess.TimeoutExpired) as error:
        print(f"Could not capture {destination.name}: {error}", file=sys.stderr)


def finish_build(build: subprocess.Popen[bytes]) -> None:
    # Let xcodebuild close its result bundle. communicate retains earlier bytes across timeouts.
    build.send_signal(signal.SIGINT)
    try:
        output, _ = build.communicate(timeout=15)
    except subprocess.TimeoutExpired:
        build.terminate()
        try:
            output, _ = build.communicate(timeout=5)
        except subprocess.TimeoutExpired:
            build.kill()
            try:
                output, _ = build.communicate(timeout=5)
            except subprocess.TimeoutExpired as error:
                # A descendant may still have the pipe open after xcodebuild exits.
                output = error.output or b""
                build.stdout.close()
                build.wait()
    print(output.decode(errors="replace"), end="", flush=True)


def stop_build(build: subprocess.Popen[bytes], results: Path, reason: str) -> int:
    print(reason, flush=True)
    results.mkdir(parents=True, exist_ok=True)
    # Keep launch failures distinct from a suite that simply ran out of time.
    label = "host-stall" if reason == HOST_STALL else "time-budget"
    (results / f"{label}.txt").write_text(reason + "\n")
    screenshot = [SCREENSHOT, "-x", str(results / f"{label}.png")]
    logs = [
        LOG, "show", "--style", "compact", "--last", "10m",
        "--predicate", 'process == "WindowServer" OR process == "PRHubMacUITests-Runner"',
    ]
    with ThreadPoolExecutor(max_workers=2) as pool:
        screen = pool.submit(capture, screenshot, results / "screencapture.log")
        system_log = pool.submit(capture, logs, results / f"{label}.log")
        finish_build(build)
        screen.result()
        system_log.result()
    return 1


def main(command: list[str], results: Path, budget_seconds: float = 25 * 60) -> int:
    monitor = LaunchMonitor()
    deadline = time.monotonic() + budget_seconds
    with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as build:
        assert build.stdout is not None
        pending = b""
        while (remaining := deadline - time.monotonic()) > 0:
            # A silent or partial line must never block the deadline. read1 reads only available bytes.
            if not select.select([build.stdout], [], [], remaining)[0]:
                break
            chunk = build.stdout.read1(65536)
            if not chunk:
                print(pending.decode(errors="replace"), end="", flush=True)
                try:
                    return build.wait(timeout=max(0, deadline - time.monotonic()))
                except subprocess.TimeoutExpired:
                    return stop_build(build, results, TIME_BUDGET)

            lines = (pending + chunk).split(b"\n")
            pending = lines.pop()
            if lines:
                output = b"\n".join(lines).decode(errors="replace")
                print(output, flush=True)
                if any(monitor.observe(line) for line in output.splitlines()):
                    print(pending.decode(errors="replace"), end="", flush=True)
                    return stop_build(build, results, HOST_STALL)

        print(pending.decode(errors="replace"), end="", flush=True)
        return stop_build(build, results, TIME_BUDGET)


if __name__ == "__main__":
    results = Path(__file__).resolve().parents[1] / "app/build/results"
    raise SystemExit(main(sys.argv[1:], results))
