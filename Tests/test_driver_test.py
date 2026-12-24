from pathlib import Path
import runpy
import sys
import tempfile
import unittest


run = runpy.run_path(str(Path(__file__).resolve().parents[1] / "Scripts/run-tests.py"))["run"]


class TestDriverTests(unittest.TestCase):
    def test_exit_status(self):
        with tempfile.TemporaryDirectory() as folder:
            for status in (0, 7):
                command = [sys.executable, "-c", f"raise SystemExit({status})"]
                self.assertEqual(run(command, 5, Path(folder)), status)

    def test_external_timeout_keeps_logs_and_stack(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            code = "import time; print('started', flush=True); time.sleep(60)"
            self.assertEqual(run([sys.executable, "-c", code], 1, root), 124)
            self.assertEqual((root / "stdout.log").read_text().strip(), "started")
            self.assertIn("Call graph", (root / "stack.txt").read_text())


if __name__ == "__main__":
    unittest.main()
