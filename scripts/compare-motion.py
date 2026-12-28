"""Gate on visible motion. Timing alone needs two consecutive paired comparisons."""
import argparse
import json
import os
import re
import socket
from hashlib import sha256
from datetime import date, timedelta
from pathlib import Path
from statistics import median


def collect(baseline, test, frames):
    rows = re.findall(r"ReviewMotion (\S+) ([01]) ([\d.]+) (-?[\d.]+)", test)
    samples = re.findall(r"MotionResult (.+?) (\d+) (\d+) (\d+)", frames)
    expected = baseline["reviewSequence"]
    size = len(expected)
    if not rows or len(rows) % size or len(samples) != len(rows):
        raise ValueError("Missing review interactions or frame samples")
    failures = set()
    rates = []
    for start in range(0, len(rows), size):
        openings = rows[start:start + size]
        if [row[0] for row in openings] != expected or not any(row[1] == "1" for row in openings):
            raise ValueError("Incomplete review sequence or no visible opening")
        for action, fits, movement, overlap in openings:
            if fits == "1" and float(movement) > baseline["maxVisibleRowMovementPt"]:
                failures.add(f"{action} moved an already visible row {float(movement):.1f} pt")
            if float(overlap) > baseline["maxButtonOverlapPt"]:
                failures.add(f"{action} obscured Send by {float(overlap):.1f} pt")
        # The first opening includes the keyboard's cold start. A missing frame is not a zero.
        warm = samples[start + 1:start + size]
        if all(int(count) >= 2 for _, count, _, _ in warm):
            rates.append(median(int(late) for _, _, late, _ in warm))
    return {"failures": sorted(failures), "samples": samples, "warmMedians": rates}


def compare_timing(baseline, result, control, previous):
    if not control:
        return
    for key in ("job", "host", "device", "day"):
        if not result[key] or result[key] != control[key]:
            raise ValueError("Timing comparison requires the same job, host, device and day")
    minimum = baseline["minimumPairedIterations"]
    if min(len(result["warmMedians"]), len(control["warmMedians"])) < minimum:
        return
    current = median(result["warmMedians"])
    reference = median(control["warmMedians"])
    increased = current > reference
    yesterday = (date.fromisoformat(result["day"]) - timedelta(days=1)).isoformat()
    streak = 1 if increased else 0
    if increased and previous and previous["day"] == yesterday and previous["device"] == result["device"]:
        streak += previous.get("paired", {}).get("streak", 0)
    result["paired"] = {"candidate": current, "control": reference, "streak": streak}
    if streak >= baseline["consecutiveDays"]:
        result["failures"].append(f"Paired median increased on two consecutive days ({reference} to {current} ms/s)")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("test", type=Path)
    parser.add_argument("frames", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--control", type=Path)
    parser.add_argument("--previous", type=Path)
    parser.add_argument("--device", default="")
    parser.add_argument("--control-only", action="store_true")
    args = parser.parse_args()
    baseline = json.loads(Path(__file__).with_name("motion-baseline.json").read_text())
    result = collect(baseline, args.test.read_text(), args.frames.read_text())
    # A pair must be produced by the same invocation, not assembled from independent runs.
    result.update(job=os.environ.get("MOTION_PAIR_ID", ""), host=sha256(socket.gethostname().encode()).hexdigest(),
                  device=args.device, day=date.today().isoformat())
    control = json.loads(args.control.read_text()) if args.control else None
    previous = json.loads(args.previous.read_text()) if args.previous else None
    compare_timing(baseline, result, control, previous)
    args.output.write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps(result))
    return int(bool(result["failures"]) and not args.control_only)


if __name__ == "__main__":
    raise SystemExit(main())
