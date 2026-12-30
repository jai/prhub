"""Stop a Mac UI run after two distinct tests fail to start their fixtures."""

import re
import signal
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HOST_STALL = "host stall: UI tests can no longer launch"
CASE = re.compile(r"^Test Case '-\[(PRHubMacUITests\.\w+ test\w+)\]' (.+)")


class LaunchMonitor:
    """Follow XCTest case events across runner restarts, including timeouts before setUp."""

    def __init__(self) -> None:
        self.starting: str | None = None
        self.previous_timeout: str | None = None
        self.launch_failed = False

    def observe(self, line: str) -> bool:
        if line.strip() == "PRHub UI fixture launched":
            self.starting = None
            self.previous_timeout = None
        if self.starting and "failed to launch" in line.lower():
            self.launch_failed = True

        case = CASE.match(line)
        if not case:
            return False
        name, event = case.groups()
        if event.startswith("started"):
            self.starting = name
            self.launch_failed = False
            return False
        if self.starting != name:
            return False
        self.starting = None
        if event.startswith("exceeded execution time allowance") or (
            event.startswith("failed") and self.launch_failed
        ):
            if self.previous_timeout and self.previous_timeout != name:
                return True
            self.previous_timeout = name
        else:
            self.previous_timeout = None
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


def stop_build(build: subprocess.Popen[str], results: Path) -> int:
    print(HOST_STALL, flush=True)
    results.mkdir(parents=True, exist_ok=True)
    (results / "host-stall.txt").write_text(HOST_STALL + "\n")
    screenshot = ["/usr/sbin/screencapture", "-x", str(results / "host-stall.png")]
    logs = [
        "/usr/bin/log", "show", "--style", "compact", "--last", "10m",
        "--predicate", 'process == "WindowServer" OR process == "PRHubMacUITests-Runner"',
    ]
    with ThreadPoolExecutor(max_workers=2) as pool:
        screen = pool.submit(capture, screenshot, results / "screencapture.log")
        system_log = pool.submit(capture, logs, results / "host-stall.log")
        # Ask xcodebuild to close its result bundle before escalating.
        build.send_signal(signal.SIGINT)
        try:
            build.communicate(timeout=15)
        except subprocess.TimeoutExpired:
            build.terminate()
            try:
                build.communicate(timeout=5)
            except subprocess.TimeoutExpired:
                build.kill()
                build.wait()
        screen.result()
        system_log.result()
    return 1


def main(command: list[str], results: Path) -> int:
    monitor = LaunchMonitor()
    with subprocess.Popen(
        command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace"
    ) as build:
        assert build.stdout is not None
        for line in build.stdout:
            print(line, end="", flush=True)
            if monitor.observe(line):
                return stop_build(build, results)
        return build.wait()


if __name__ == "__main__":
    results = Path(__file__).resolve().parents[1] / "app/build/results"
    raise SystemExit(main(sys.argv[1:], results))
