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

    def test_move_accuracy_is_100_for_improving_move(self):
        self.assertEqual(MODULE.move_accuracy(0.004, 100, -100), 100.0)

    def test_move_accuracy_penalizes_expected_score_loss(self):
        self.assertLess(MODULE.move_accuracy(0.004, 100, 300), 100.0)
        self.assertGreaterEqual(MODULE.move_accuracy(0.004, 100, 300), 0.0)

    def test_game_accuracy_uses_harmonic_mean(self):
        score = MODULE.game_accuracy([100.0, 50.0])
        self.assertAlmostEqual(score, 66.6666666667, places=6)

    def test_game_accuracy_omits_empty_and_invalid_scores(self):
        self.assertIsNone(MODULE.game_accuracy([]))
        self.assertAlmostEqual(MODULE.game_accuracy([100.0, float("nan")]), 100.0)

    def test_app_evaluation_matches_tenths_of_a_pawn(self):
        self.assertEqual(MODULE.app_evaluation_centipawns("+1.4"), 140)
        self.assertEqual(MODULE.app_evaluation_centipawns("-0.3"), -30)

    def test_app_mate_and_missing_evaluations_are_omitted(self):
        self.assertIsNone(MODULE.app_evaluation_centipawns("mate in 3"))
        self.assertIsNone(MODULE.app_evaluation_centipawns("mated in 2"))
        self.assertIsNone(MODULE.app_evaluation_centipawns(None))

    def test_log_loss_prefers_correct_slope(self):
        samples = [
            (cp, MODULE.sigmoid(0.0035, cp))
            for cp in range(-900, 901, 30)
        ]
        self.assertLess(MODULE.log_loss(0.0035, samples), MODULE.log_loss(0.01, samples))


if __name__ == "__main__":
    unittest.main()
