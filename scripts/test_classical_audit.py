"""Offline unit tests for scripts/audit_classical.py."""

from __future__ import annotations

import json
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import audit_classical  # noqa: E402

REPO_ROOT = Path(__file__).resolve().parent.parent


class ClassicalAuditTests(unittest.TestCase):
    def _copy_engine(self, tmpdir: str) -> Path:
        root = Path(tmpdir)
        engine = root / "engine"
        shutil.copytree(REPO_ROOT / "engine" / "src", engine / "src")
        shutil.copytree(REPO_ROOT / "engine" / "data", engine / "data")
        shutil.copy2(REPO_ROOT / "engine" / "Cargo.toml", engine / "Cargo.toml")
        shutil.copy2(REPO_ROOT / "engine" / "Cargo.lock", engine / "Cargo.lock")
        shutil.copy2(REPO_ROOT / "engine" / "build.rs", engine / "build.rs")
        return root

    def test_current_repo_passes_source_and_manifest_audit(self):
        report = audit_classical.run_audit(REPO_ROOT)
        self.assertEqual(report["status"], "passed")
        self.assertEqual(
            report["source_audit"]["manifest"]["package"], "epsilon-engine"
        )
        self.assertEqual(report["source_audit"]["manifest"]["features"], [])
        self.assertEqual(
            report["source_audit"]["assets"]["data_files"], ["book.txt", "openings.tsv"]
        )

    def test_rejects_external_or_neural_dependency_in_cargo_toml(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = self._copy_engine(tmp)
            cargo = root / "engine" / "Cargo.toml"
            cargo.write_text(
                cargo.read_text() + '\n[dependencies]\nort = "2.0"\n', encoding="utf-8"
            )
            with self.assertRaisesRegex(ValueError, "dependencies"):
                audit_classical.audit_manifest(root / "engine")

    def test_rejects_unapproved_features_in_cargo_toml(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = self._copy_engine(tmp)
            cargo = root / "engine" / "Cargo.toml"
            cargo.write_text(
                cargo.read_text() + "\n[features]\nnnue = []\n", encoding="utf-8"
            )
            with self.assertRaisesRegex(ValueError, "features"):
                audit_classical.audit_manifest(root / "engine")

    def test_rejects_unexpected_bundled_model_asset(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = self._copy_engine(tmp)
            (root / "engine" / "data" / "net.nnue").write_bytes(b"fake")
            with self.assertRaisesRegex(ValueError, "Unexpected data files"):
                audit_classical.audit_assets(root / "engine")

    def test_rejects_include_bytes_and_network_or_delegation_in_src(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = self._copy_engine(tmp)
            eval_rs = root / "engine" / "src" / "eval.rs"
            original = eval_rs.read_text(encoding="utf-8")

            eval_rs.write_text(
                original + '\nstatic W: &[u8] = include_bytes!("../data/book.txt");\n',
                encoding="utf-8",
            )
            with self.assertRaisesRegex(ValueError, "include_bytes!"):
                audit_classical.audit_sources(root / "engine")

            eval_rs.write_text(
                original + "\nuse std::net::TcpStream;\n", encoding="utf-8"
            )
            with self.assertRaisesRegex(ValueError, "network_io"):
                audit_classical.audit_sources(root / "engine")

            eval_rs.write_text(
                original
                + '\nfn f() { let _ = std::process::Command::new("stockfish"); }\n',
                encoding="utf-8",
            )
            with self.assertRaisesRegex(ValueError, "subprocess_delegation"):
                audit_classical.audit_sources(root / "engine")

            eval_rs.write_text(
                original + "\nfn f() -> i32 { nnue_eval() }\n", encoding="utf-8"
            )
            with self.assertRaisesRegex(ValueError, "neural_loader"):
                audit_classical.audit_sources(root / "engine")

    def test_rejects_runtime_and_computed_asset_loading(self):
        with tempfile.TemporaryDirectory() as tmp:
            engine = self._copy_engine(tmp) / "engine"
            probe = engine / "src" / "probe.rs"
            for expr, rule in [
                ('std::fs::read("weights")', "runtime_asset_loading"),
                ('include_str!(concat!("a", "b"))', "include_str!"),
            ]:
                probe.write_text(expr, encoding="utf-8")
                with self.assertRaisesRegex(ValueError, rule):
                    audit_classical.audit_sources(engine)

    def test_rejects_default_tablebase_hook_assignment(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = self._copy_engine(tmp)
            search_rs = root / "engine" / "src" / "search.rs"
            text = search_rs.read_text(encoding="utf-8").replace(
                "tb_probe: None,", "tb_probe: Some(dummy_tb),", 1
            )
            search_rs.write_text(text, encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "tablebase_hook_assigned"):
                audit_classical.audit_sources(root / "engine")

    def test_multiline_probe_assignments_report_start_line(self):
        with tempfile.TemporaryDirectory() as tmp:
            engine = self._copy_engine(tmp) / "engine"
            probe = engine / "src" / "probe.rs"
            for assignment in (
                "tb_probe:\n  Some(dummy),",
                "engine.tb_probe\n = // comment\n Some(dummy);",
                "engine.tb_probe = /* nested /* comment */ */\n Option::Some(dummy);",
            ):
                with self.subTest(assignment=assignment):
                    probe.write_text("// tb_probe: Some(ignored)\n" + assignment)
                    with self.assertRaisesRegex(
                        ValueError, r"probe.rs:2: .*tablebase_hook_assigned"
                    ):
                        audit_classical.audit_sources(engine)

    def test_mirror_checks_full_fen_and_each_contribution(self):
        fen = "4k2r/8/8/3pP3/8/8/8/R3K3 w Qk d6 0 17"
        other = "r3k3/8/8/8/3Pp3/8/8/4K2R b Kq d3 0 17"
        orig = dict(
            fen=fen,
            sideToMove="white",
            phase=4,
            scale=64,
            eg=1,
            terms={"passedPawns": {"white": [1, 2], "black": [0, 1]}},
        )
        flip = dict(
            orig,
            fen=other,
            sideToMove="black",
            terms={"passedPawns": {"white": [0, 1], "black": [1, 2]}},
        )
        audit_classical.verify_mirror(fen, orig, flip)
        for bad in (
            fen.replace(" w ", " b "),
            other.replace("Kq", "Qk"),
            other.replace("d3", "d6"),
            other.replace("17", "18"),
        ):
            with (
                self.subTest(fen=bad),
                self.assertRaisesRegex(ValueError, "mirrored FEN"),
            ):
                audit_classical.verify_mirror(fen, orig, dict(flip, fen=bad))
        with self.assertRaisesRegex(ValueError, "Side to move"):
            audit_classical.verify_mirror(fen, orig, dict(flip, sideToMove="white"))
        # Adding the same offset to both colors preserves every net score.
        shifted = {"passedPawns": {"white": [2, 3], "black": [3, 4]}}
        with self.assertRaisesRegex(ValueError, "passedPawns"):
            audit_classical.verify_mirror(fen, orig, dict(flip, terms=shifted))
        with self.assertRaisesRegex(ValueError, "term names"):
            audit_classical.verify_mirror(fen, orig, dict(flip, terms={}))

    def test_eval_json_invariant_checker(self):
        sample = {
            "fen": "startpos",
            "sideToMove": "white",
            "evalKind": "classical-only",
            "phase": 24,
            "maxPhase": 24,
            "scale": 64,
            "mg": 0,
            "eg": 0,
            "scaledEg": 0,
            "whiteTotal": 0,
            "tempo": 14,
            "sideToMoveEval": 14,
            "terms": {
                "material": {"white": [0, 0], "black": [0, 0], "net": [0, 0]},
                "position": {"white": [0, 0], "black": [0, 0], "net": [0, 0]},
                "mobility": {"white": [0, 0], "black": [0, 0], "net": [0, 0]},
                "pawns": {"white": [0, 0], "black": [0, 0], "net": [0, 0]},
                "pieces": {"white": [0, 0], "black": [0, 0], "net": [0, 0]},
                "king": {"white": [0, 0], "black": [0, 0], "net": [0, 0]},
                "doubledPawns": {"white": [0, 0], "black": [0, 0], "net": [0, 0]},
                "isolatedPawns": {"white": [0, 0], "black": [0, 0], "net": [0, 0]},
                "passedPawns": {"white": [0, 0], "black": [0, 0], "net": [0, 0]},
                "connectedPawns": {"white": [0, 0], "black": [0, 0], "net": [0, 0]},
                "bishopPair": {"white": [0, 0], "black": [0, 0], "net": [0, 0]},
                "rookOpenFile": {"white": [0, 0], "black": [0, 0], "net": [0, 0]},
                "rookSemiOpenFile": {"white": [0, 0], "black": [0, 0], "net": [0, 0]},
                "rookSeventh": {"white": [0, 0], "black": [0, 0], "net": [0, 0]},
                "kingShelter": {"white": [0, 0], "black": [0, 0], "net": [0, 0]},
                "kingAttacks": {"white": [0, 0], "black": [0, 0], "net": [0, 0]},
            },
        }
        audit_classical.verify_eval_json_invariants(sample)
        neg = json.loads(json.dumps(sample))
        neg["sideToMove"] = "black"
        neg["phase"] = 6
        neg["scale"] = 32
        neg["mg"] = -25
        neg["eg"] = -31
        neg["scaledEg"] = -15
        neg["whiteTotal"] = -17
        neg["tempo"] = -14
        neg["sideToMoveEval"] = 31
        neg["terms"]["material"] = {
            "white": [0, 0],
            "black": [25, 31],
            "net": [-25, -31],
        }
        audit_classical.verify_eval_json_invariants(neg)

        broken = json.loads(json.dumps(sample))
        broken["sideToMoveEval"] = 99
        with self.assertRaisesRegex(ValueError, "Side-to-move eval mismatch"):
            audit_classical.verify_eval_json_invariants(broken)


if __name__ == "__main__":
    unittest.main()
