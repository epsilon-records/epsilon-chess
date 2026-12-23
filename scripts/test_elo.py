import io
import json
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch

import check_elo_anchors
import elo_fit
import gauntlet_anchors as anchors


class Screening(unittest.TestCase):
    @patch("check_elo_anchors.subprocess.run")
    def test_advertised_range(self, run):
        run.return_value.stdout = (
            "option name UCI_LimitStrength type check default false\n"
            "option name UCI_Elo type spin default 1500 min 1500 max 3000\n"
        )
        limits = check_elo_anchors.validate("sf", "1500 3000")
        self.assertEqual(limits, dict(min=1500, max=3000, settings=[1500, 3000]))
        for levels in ("1500 3700", "1500 1500", "1499"):
            with self.assertRaises(SystemExit):
                check_elo_anchors.validate("sf", levels)

    def report(self, outcomes, settings=(2000, 2800)):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "games.pgn"
            path.with_name("metadata.json").write_text(
                json.dumps(
                    {
                        "uci_elo": dict(min=1500, max=3000, settings=settings),
                        "games_per_level": 4,
                    }
                )
            )
            with path.open("w") as f:
                for i, outcome in enumerate(outcomes):
                    white, black = "Epsilon", f"SF{settings[i // 4]}"
                    if i % 2:
                        white, black = black, white
                    result = {"W": "1-0", "L": "0-1", "D": "1/2-1/2"}[outcome]
                    print(
                        f'[White "{white}"]\n[Black "{black}"]\n[Result "{result}"]\n\n1. e4 {result}',
                        file=f,
                    )
            output = io.StringIO()
            with redirect_stdout(output):
                self.next_pool = elo_fit.main([path])
            return output.getvalue()

    def test_reversed_colors(self):
        report = self.report("WLWDLWLD")
        self.assertIn("3/1/0", report)
        self.assertIn("Nominal fit 2400", report)
        self.assertIn("uncalibrated", report)

    def test_refusals(self):
        self.assertIn("stronger", self.report("WLWLWLWL"))
        self.assertIn("weaker", self.report("LWLWLWLW"))
        self.assertIn("decisive", self.report("DDDDDDDD"))
        self.assertIn("incomplete", self.report("WLWL"))
        self.assertIn("unsupported", self.report("WLWDLWLD", (2000, 3700)))
        self.assertIn("bracket", self.report("WLWDLWLD", (2000, 2050)))

    def test_pool_recenters_and_widens_without_publishing_unbracketed_fit(self):
        self.report("WLWDLWLD")
        self.assertEqual(self.next_pool[2], 2400)
        self.assertEqual(len(set(self.next_pool)), 5)
        report = self.report("WLWDLWLD", (2000, 2050))
        self.assertNotIn("Nominal fit", report)
        self.assertLess(self.next_pool[0], 2000)
        self.assertGreater(self.next_pool[-1], 2050)

    def test_sweeps_extend_extremes_even_for_wide_pools(self):
        self.report("WLWLWLWL")
        self.assertGreater(self.next_pool[-1], 2800)
        self.report("LWLWLWLW")
        self.assertLess(self.next_pool[0], 2000)

    def test_unusable_results_do_not_set_anchors(self):
        for outcomes in ("DDDDDDDD", "WLWL", ""):
            self.report(outcomes)
            self.assertIsNone(self.next_pool)

    def test_range_limits_preserve_distinct_levels(self):
        for center in (1000, 3500):
            for high in (1504, 1763, 3190):
                pool = elo_fit.next_levels(center, 400, 1500, high)
                self.assertEqual(len(set(pool)), 5)
                self.assertTrue(1500 <= min(pool) < max(pool) <= high)

    def test_handoff_requires_matching_revision_and_time_control(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp)
            (path / "metadata.json").write_text(
                json.dumps(dict(engine_commit="abc", time_control="10+0.1"))
            )
            saved = path / "next-anchors.json"
            with (
                patch("elo_fit.main", return_value=anchors.DEFAULT),
                redirect_stdout(io.StringIO()),
            ):
                (path / "sf2550.pgn").touch()
                anchors.report(path)
            self.assertEqual(anchors.previous(path, "abc", "10+0.1"), anchors.DEFAULT)
            self.assertIsNone(anchors.previous(path, "abc", "5+0"))
            self.assertIsNone(anchors.previous(path, "def", "10+0.1"))
            for invalid in ([2400] * 5, ["bad"], [True, 2, 3, 4, 5]):
                saved.write_text(json.dumps(invalid))
                self.assertIsNone(anchors.previous(path, "abc", "10+0.1"))

    @patch("gauntlet_anchors.subprocess.run")
    @patch("gauntlet_anchors.subprocess.check_output")
    def test_history_skips_branch_and_unusable_run(self, listing, download):
        listing.return_value = json.dumps(
            [
                dict(headBranch=branch, event=event, databaseId=i, headSha="abc")
                for i, (branch, event) in enumerate(
                    [
                        ("dev", "workflow_dispatch"),
                        ("main", "pull_request"),
                        ("main", "schedule"),
                        ("main", "workflow_dispatch"),
                    ]
                )
            ]
        )
        with patch("gauntlet_anchors.previous", side_effect=[None, anchors.DEFAULT]):
            self.assertEqual(anchors.history("10+0.1"), (anchors.DEFAULT, "3"))
        self.assertEqual(download.call_count, 2)

    @patch("gauntlet_anchors.history")
    @patch("check_elo_anchors.bounds", return_value=(1500, 2800))
    def test_override_and_new_opponent_limits(self, bounds, history):
        self.assertEqual(anchors.select("sf", "2100 2500", "10+0.1")[0], [2100, 2500])
        with self.assertRaises(SystemExit):
            anchors.select("sf", "3100", "10+0.1")
        history.assert_not_called()
        history.return_value = anchors.DEFAULT, "12"
        self.assertEqual(anchors.select("sf", "", "10+0.1")[0][-1], 2800)
