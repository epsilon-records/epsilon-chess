import io
import json
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch

import check_elo_anchors
import elo_fit


class Screening(unittest.TestCase):
    @patch("check_elo_anchors.subprocess.run")
    def test_advertised_range(self, run):
        run.return_value.stdout = ("option name UCI_LimitStrength type check default false\n"
                                   "option name UCI_Elo type spin default 1500 min 1500 max 3000\n")
        limits = check_elo_anchors.validate("sf", "1500 3000")
        self.assertEqual(limits, dict(min=1500, max=3000, settings=[1500, 3000]))
        for levels in ("1500 3700", "1500 1500", "1499"):
            with self.assertRaises(SystemExit):
                check_elo_anchors.validate("sf", levels)

    def report(self, outcomes, settings=(2000, 2800)):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "games.pgn"
            path.with_name("metadata.json").write_text(json.dumps({
                "uci_elo": dict(min=1500, max=3000, settings=settings),
                "games_per_level": 4,
            }))
            with path.open("w") as f:
                for i, outcome in enumerate(outcomes):
                    white, black = "Epsilon", f"SF{settings[i // 4]}"
                    if i % 2:
                        white, black = black, white
                    result = {"W": "1-0", "L": "0-1", "D": "1/2-1/2"}[outcome]
                    print(f'[White "{white}"]\n[Black "{black}"]\n[Result "{result}"]\n\n1. e4 {result}', file=f)
            output = io.StringIO()
            with redirect_stdout(output):
                elo_fit.main([path])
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
