import importlib.util
import math
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "calibrate-accuracy.py"
SPEC = importlib.util.spec_from_file_location("calibrate_accuracy", SCRIPT)
MODULE = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
SPEC.loader.exec_module(MODULE)


class CalibrationMathTests(unittest.TestCase):
    def test_expected_score_is_symmetric(self):
        for cp in (0, 25, 100, 400, 900):
            self.assertAlmostEqual(
                MODULE.sigmoid(0.004, cp) + MODULE.sigmoid(0.004, -cp),
                1.0,
                places=12,
            )

    def test_expected_score_is_monotonic(self):
        scores = [MODULE.sigmoid(0.004, cp) for cp in range(-1000, 1001, 50)]
        self.assertEqual(scores, sorted(scores))

    def test_centipawn_input_is_clamped(self):
        self.assertEqual(MODULE.sigmoid(0.004, 1000), MODULE.sigmoid(0.004, 5000))
        self.assertEqual(MODULE.sigmoid(0.004, -1000), MODULE.sigmoid(0.004, -5000))

    def test_fit_recovers_synthetic_calibration(self):
        expected_k = 0.004
        samples = [
            (cp, MODULE.sigmoid(expected_k, cp))
            for cp in range(-950, 951, 25)
        ]
        fitted = MODULE.fit_slope(samples)
        self.assertAlmostEqual(fitted, expected_k, delta=0.00002)

    def test_log_loss_prefers_correct_slope(self):
        samples = [
            (cp, MODULE.sigmoid(0.0035, cp))
            for cp in range(-900, 901, 30)
        ]
        self.assertLess(MODULE.log_loss(0.0035, samples), MODULE.log_loss(0.01, samples))


if __name__ == "__main__":
    unittest.main()
