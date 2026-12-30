"""Check the runner's result files before a green test job can leave CI."""

import json
import subprocess
import sys
import xml.etree.ElementTree as ET
from pathlib import Path


def executed(report: Path) -> int:
    if report.suffix == ".xcresult":
        summary = json.loads(subprocess.check_output(
            ["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(report)]
        ))
        return summary["totalTestCount"] - summary["skippedTests"]

    # SwiftPM and Vitest both write xUnit. Count individual cases, not nested suite totals.
    return sum(case.find("skipped") is None for case in ET.parse(report).iter("testcase"))


def main() -> None:
    minimum = int(sys.argv[1])
    reports = [Path(arg) for arg in sys.argv[2:]]
    count = sum(executed(report) for report in reports)
    if count < minimum:
        raise SystemExit(f"{reports[0]}: executed {count} tests, expected at least {minimum}")
    print(f"{reports[0]}: executed {count} tests (minimum {minimum})")


if __name__ == "__main__":
    main()
