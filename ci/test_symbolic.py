import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import check_symbolic as checker


class SymbolicGateTests(unittest.TestCase):
    def setUp(self):
        self.positive = "\n".join(f"[PASS] {name}(uint32)" for name in sorted(checker.EXPECTED))
        self.negative = "Counterexample:\n p_x_uint8_01 = 1\n[FAIL] check_falseClaim(uint8)"

    def test_valid_campaign_controls(self):
        self.assertTrue(checker.positive_passes(0, self.positive))
        self.assertTrue(checker.negative_passes(1, self.negative))

    def test_duplicate_or_missing_positive_is_rejected(self):
        self.assertFalse(checker.positive_passes(0, self.positive + "\n[PASS] check_feeQuarter(uint32)"))
        self.assertFalse(checker.positive_passes(0, self.positive.replace("[PASS] check_feeQuarter", "[SKIP] check_feeQuarter")))

    def test_negative_requires_expected_failure_and_concrete_result(self):
        for code, log in [(0, self.negative), (1, "[FAIL] check_falseClaim(uint8)"),
                          (1, "Counterexample:\n[FAIL] check_falseClaim(uint8)"),
                          (1, self.negative.replace("= 1", "= 0")),
                          (1, self.negative.replace("= 1", "= 256")),
                          (1, self.negative + "\n[FAIL] check_unexpected(uint8)"),
                          (None, self.negative), (124, self.negative)]:
            self.assertFalse(checker.negative_passes(code, log))

    def test_inconclusive_marker_cannot_pass_either_gate(self):
        for marker in ["[TIMEOUT]", "[UNKNOWN]", "[ERROR]", "counterexample-unknown",
                       "counterexample-invalid", "PROCESS TIMEOUT"]:
            self.assertFalse(checker.positive_passes(0, self.positive + marker))
            self.assertFalse(checker.negative_passes(1, self.negative + marker))

    def test_timeout_replaces_stale_success_with_inconclusive_summary(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            output = root / "reports" / "symbolic"
            output.mkdir(parents=True)
            (output / "summary.json").write_text('{"status":"passed"}')
            with patch.object(checker.subprocess, "run", side_effect=subprocess.TimeoutExpired("halmos", 240, output=b"partial")):
                self.assertEqual(checker.run(root=root, halmos="halmos"), 1)
            summary = json.loads((output / "summary.json").read_text())
            self.assertEqual(summary["status"], "inconclusive")
            self.assertEqual(summary["negativeControl"], "not_confirmed")
            self.assertFalse(summary["productionApproved"])
            self.assertIn("PROCESS TIMEOUT", (output / "MathSymbolicTest.log").read_text())


if __name__ == "__main__":
    unittest.main()
