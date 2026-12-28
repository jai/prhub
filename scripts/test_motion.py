"""Exercise pairing and the two-day rule without invoking a simulator or writing to GitHub."""
import json
import runpy
import unittest
from pathlib import Path

SCRIPT = Path(__file__).with_name("compare-motion.py")
COMPARE = runpy.run_path(str(SCRIPT))
BASELINE = json.loads(SCRIPT.with_name("motion-baseline.json").read_text())


def sample(rate, day="2026-12-28", count=5):
    return {"device": "iPad", "host": "one", "job": day, "day": day,
            "warmMedians": [rate] * count, "failures": []}


class MotionTests(unittest.TestCase):
    def test_unpaired_ms_per_second_is_a_trend(self):
        result = sample(374)
        COMPARE["compare_timing"](BASELINE, result, None, None)
        self.assertEqual(result["failures"], [])

    def test_same_job_and_host_required(self):
        for field in ("host", "job", "device", "day"):
            result, control = sample(374), sample(103)
            control[field] = "other"
            with self.assertRaises(ValueError):
                COMPARE["compare_timing"](BASELINE, result, control, None)

    def test_five_per_side_and_consecutive_days_required(self):
        compare = COMPARE["compare_timing"]
        first = sample(200, "2026-12-27")
        compare(BASELINE, first, sample(100, "2026-12-27"), None)
        self.assertFalse(first["failures"])
        for count in (4, 5):
            result = sample(300, count=count)
            compare(BASELINE, result, sample(100), first)
            self.assertEqual(bool(result["failures"]), count == 5)
        gap = sample(300, "2026-12-29")
        compare(BASELINE, gap, sample(100, "2026-12-29"), first)
        self.assertFalse(gap["failures"])
        recovered = sample(90)
        compare(BASELINE, recovered, sample(100), first)
        self.assertFalse(recovered["failures"])

    def test_visible_row_and_send_gate(self):
        rows = ["ReviewMotion " + action + " 1 0 -90" for action in BASELINE["reviewSequence"]]
        frames = "MotionResult Review 30 374 219\n" * 4
        collect = COMPARE["collect"]
        self.assertFalse(collect(BASELINE, "\n".join(rows), frames)["failures"])
        rows[1] = "ReviewMotion request-changes 1 2.1 -90"
        rows[3] = "ReviewMotion comment 1 0 1"
        self.assertEqual(len(collect(BASELINE, "\n".join(rows), frames)["failures"]), 2)


if __name__ == "__main__":
    unittest.main()
