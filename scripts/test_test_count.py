import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


class TestCount(unittest.TestCase):
    def test_only_executed_cases_count_toward_the_floor(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            report = Path(directory) / "results.xml"
            command = [sys.executable, "-I", str(Path(__file__).with_name("check_test_count.py")), "1", str(report)]
            for cases in ("", "<testcase name='disabled'><skipped/></testcase>"):
                report.write_text(f"<testsuite>{cases}</testsuite>")
                result = subprocess.run(command, capture_output=True, text=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("executed 0 tests", result.stderr)
            report.write_text("<testsuite><testcase name='ran'/></testsuite>")
            subprocess.run(command, check=True, capture_output=True)


if __name__ == "__main__":
    unittest.main()
