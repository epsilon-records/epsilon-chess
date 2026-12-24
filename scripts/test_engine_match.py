"""Unit tests for command construction without launching chess engines."""

import importlib.util
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace

SCRIPT = Path(__file__).with_name("engine_match.py")
spec = importlib.util.spec_from_file_location("engine_match", SCRIPT)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class EngineMatchTests(unittest.TestCase):
    def test_paired_games_and_options(self):
        args = SimpleNamespace(
            cutechess="/usr/bin/cutechess-cli",
            engine="/tmp/epsilon",
            opponent="/tmp/opponent",
            time_control="40/60+0.5",
            threads=2,
            hash=128,
            pairs=12,
            concurrency=1,
        )
        command = module.command(args, Path("/tmp/match/games.pgn"))
        self.assertEqual(command[command.index("-games") + 1], "2")
        self.assertEqual(command[command.index("-rounds") + 1], "12")
        self.assertIn("-repeat", command)
        self.assertIn("option.OwnBook=false", command)
        self.assertIn("option.Threads=2", command)
        self.assertIn("option.Hash=128", command)
        self.assertIn("proto=uci", command)

    def test_positive_validation(self):
        self.assertEqual(module.positive("3"), 3)
        with self.assertRaises(module.argparse.ArgumentTypeError):
            module.positive("0")

    def test_sha256(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "engine"
            path.write_bytes(b"abc")
            self.assertEqual(
                module.sha256(str(path)),
                "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
            )


if __name__ == "__main__":
    unittest.main()
