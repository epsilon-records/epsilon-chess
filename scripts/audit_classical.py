#!/usr/bin/env python3
"""Audit Epsilon Chess's native Rust engine for classical-only compliance.

Checks:
1. Manifest and lockfile (`engine/Cargo.toml`, `engine/Cargo.lock`): rejects
   external/neural crate dependencies and unreviewed Cargo features.
2. Bundled assets (`engine/data/` and `include_str!`/`include_bytes!`): rejects
   binary/model blobs and unexpected embedded assets.
3. Rust engine source (`engine/src/`, `engine/build.rs`): rejects network I/O,
   dynamic loading, subprocess delegation in `engine/src/`, neural eval/policy
   references, and default tablebase hooks in the rated path.
4. Optional compiled UCI binary (`--binary`): queries `uci`, `compiler`,
   `audit`, `export_net`, and `evaljson` on representative and mirrored
   positions, checking build metadata, invariants, and score symmetry.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import subprocess
import sys
import tomllib
from pathlib import Path

EXPECTED_DATA_FILES = {"book.txt", "openings.tsv"}
EXPECTED_INCLUDE_STRS = {"../data/book.txt", "../data/openings.tsv"}
FORBIDDEN_ASSET_EXTS = {
    ".nnue",
    ".onnx",
    ".pt",
    ".pth",
    ".safetensors",
    ".tflite",
    ".pb",
    ".bin",
    ".gguf",
    ".weights",
}

REPRESENTATIVE_EVAL_COMMANDS = [
    ("startpos", "position startpos"),
    (
        "kiwipete",
        "position fen r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1",
    ),
    (
        "opposite_color_bishops",
        "position fen 4k3/pp3ppp/8/8/2B5/8/PP3PPP/2b1K3 w - - 0 1",
    ),
]

# Patterns forbidden in non-comment Rust source under engine/src/ (and engine/build.rs where noted).
FORBIDDEN_SOURCE_PATTERNS = [
    (
        "network_io",
        re.compile(
            r"\b(?:std::net|TcpStream|TcpListener|UdpSocket|reqwest|ureq|hyper|isahc)\b"
        ),
    ),
    (
        "dynamic_loading",
        re.compile(r"\b(?:libloading|dlopen|dlsym|LoadLibrary[AW]?)\b"),
    ),
    (
        "neural_dependency",
        re.compile(
            r"\b(?:nnue|onnxruntime|ort|candle_core|candle_nn|tch|burn|tflite|safetensors)\b",
            re.IGNORECASE,
        ),
    ),
    (
        "neural_loader",
        re.compile(
            r"\b(?:load_net|eval_net|neural_eval|neural_policy|nnue_eval)\b",
            re.IGNORECASE,
        ),
    ),
    (
        "tablebase_hook_assigned",
        re.compile(
            r"\btb_probe\s*[:=]\s*(?:(?:std|core)\s*::\s*option\s*::\s*)?(?:Option\s*::\s*)?Some\b"
        ),
    ),
]
FORBIDDEN_SRC_ONLY_PATTERNS = [
    (
        "runtime_asset_loading",
        re.compile(r"\b(?:File::open|fs::read(?:_to_string)?|read_to_end)\b"),
    ),
    (
        "subprocess_delegation",
        re.compile(r"\b(?:std::process::Command|Command::new)\b"),
    ),
]
FORBIDDEN_MACRO_RE = re.compile(r"\binclude_bytes\s*!")
INCLUDE_STR_RE = re.compile(r'\binclude_str!\s*\(\s*"([^"]+)"\s*\)')


def strip_rust_comments(source: str) -> str:
    """Remove // and nested /* */ comments while preserving string literals."""
    out: list[str] = []
    i = 0
    n = len(source)
    block_depth = 0
    in_string = False
    in_char = False
    while i < n:
        ch = source[i]
        nxt = source[i + 1] if i + 1 < n else ""
        if block_depth > 0:
            if ch == "/" and nxt == "*":
                block_depth += 1
                i += 2
                continue
            if ch == "*" and nxt == "/":
                block_depth -= 1
                i += 2
                continue
            if ch == "\n":
                out.append("\n")
            i += 1
            continue
        if in_string:
            out.append(ch)
            if ch == "\\" and i + 1 < n:
                out.append(nxt)
                i += 2
                continue
            if ch == '"':
                in_string = False
            i += 1
            continue
        if in_char:
            out.append(ch)
            if ch == "\\" and i + 1 < n:
                out.append(nxt)
                i += 2
                continue
            if ch == "'":
                in_char = False
            i += 1
            continue
        if ch == "/" and nxt == "/":
            while i < n and source[i] != "\n":
                i += 1
            continue
        if ch == "/" and nxt == "*":
            block_depth = 1
            i += 2
            continue
        if ch == '"':
            in_string = True
            out.append(ch)
            i += 1
            continue
        # Only treat single quote as char literal if closed on the same line (not lifetime `'a`).
        if ch == "'" and (nxt == "\\" or (i + 2 < n and source[i + 2] == "'")):
            in_char = True
            out.append(ch)
            i += 1
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def audit_manifest(engine_dir: Path) -> dict:
    manifest_path = engine_dir / "Cargo.toml"
    lock_path = engine_dir / "Cargo.lock"
    manifest = tomllib.loads(manifest_path.read_text(encoding="utf-8"))
    pkg = manifest.get("package", {})
    if pkg.get("name") != "epsilon-engine":
        raise ValueError(
            f"Unexpected package name in {manifest_path}: {pkg.get('name')!r}"
        )

    for section in ("dependencies", "dev-dependencies", "build-dependencies"):
        if manifest.get(section):
            raise ValueError(
                f"Unexpected [{section}] in {manifest_path}: {sorted(manifest[section])}"
            )
    for target_cfg, target_table in manifest.get("target", {}).items():
        for section in ("dependencies", "dev-dependencies", "build-dependencies"):
            if target_table.get(section):
                raise ValueError(
                    f"Unexpected target.{target_cfg}.{section} in {manifest_path}"
                )
    if manifest.get("features"):
        raise ValueError(
            f"Unexpected [features] in {manifest_path}: {sorted(manifest['features'])}"
        )

    if not lock_path.is_file():
        raise ValueError(f"Missing lockfile: {lock_path}")
    lock = tomllib.loads(lock_path.read_text(encoding="utf-8"))
    lock_packages = [p.get("name", "") for p in lock.get("package", [])]
    if lock_packages != ["epsilon-engine"]:
        raise ValueError(f"Unexpected packages in {lock_path}: {lock_packages}")

    return {
        "package": pkg.get("name"),
        "version": pkg.get("version"),
        "license": pkg.get("license"),
        "features": [],
        "lock_packages": lock_packages,
    }


def audit_assets(engine_dir: Path) -> dict:
    data_dir = engine_dir / "data"
    if not data_dir.is_dir():
        raise ValueError(f"Missing engine data directory: {data_dir}")
    actual_files = {p.name for p in data_dir.iterdir() if p.is_file()}
    extra = sorted(actual_files - EXPECTED_DATA_FILES)
    missing = sorted(EXPECTED_DATA_FILES - actual_files)
    if extra or missing:
        raise ValueError(
            f"Unexpected data files in {data_dir}: extra={extra}, missing={missing}"
        )
    subdirs = [p.name for p in data_dir.iterdir() if p.is_dir()]
    if subdirs:
        raise ValueError(f"Unexpected subdirectories in {data_dir}: {subdirs}")
    for name in sorted(actual_files):
        path = data_dir / name
        if path.suffix.lower() in FORBIDDEN_ASSET_EXTS:
            raise ValueError(f"Forbidden asset extension: {path}")
        path.read_text(encoding="utf-8")
    return {"data_files": sorted(actual_files)}


def audit_sources(engine_dir: Path) -> dict:
    files: list[Path] = []
    build_rs = engine_dir / "build.rs"
    if build_rs.is_file():
        files.append(build_rs)
    src_dir = engine_dir / "src"
    if not src_dir.is_dir():
        raise ValueError(f"Missing Rust source directory: {src_dir}")
    files.extend(sorted(src_dir.rglob("*.rs")))

    include_strs: list[str] = []
    violations: list[str] = []
    for path in files:
        rel = path.relative_to(engine_dir).as_posix()
        stripped = strip_rust_comments(path.read_text(encoding="utf-8"))
        if FORBIDDEN_MACRO_RE.search(stripped):
            violations.append(f"{rel}: include_bytes! is forbidden in classical engine")
        if len(re.findall(r"\binclude_str\s*!", stripped)) != len(
            INCLUDE_STR_RE.findall(stripped)
        ):
            violations.append(f"{rel}: unsupported include_str! expression")
        for match in INCLUDE_STR_RE.finditer(stripped):
            target = match.group(1)
            include_strs.append(target)
            if rel != "src/book.rs" or target not in EXPECTED_INCLUDE_STRS:
                violations.append(f"{rel}: unapproved include_str! target {target!r}")
        rules = FORBIDDEN_SOURCE_PATTERNS
        if rel.startswith("src/"):
            rules = rules + FORBIDDEN_SRC_ONLY_PATTERNS
        for rule, pattern in rules:
            for match in pattern.finditer(stripped):
                line_no = stripped.count("\n", 0, match.start()) + 1
                violations.append(f"{rel}:{line_no}: forbidden pattern ({rule})")

    if violations:
        raise ValueError("Source audit failed:\n  - " + "\n  - ".join(violations))
    return {"scanned_files": len(files), "include_strs": sorted(set(include_strs))}


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def verify_eval_json_invariants(payload: dict) -> None:
    if payload.get("evalKind") != "classical-only":
        raise ValueError(
            f"Unexpected evalKind in evaljson: {payload.get('evalKind')!r}"
        )
    terms = payload["terms"]
    buckets = ("material", "position", "mobility", "pawns", "pieces", "king")
    mg = sum(terms[b]["net"][0] for b in buckets)
    eg = sum(terms[b]["net"][1] for b in buckets)
    if mg != payload["mg"] or eg != payload["eg"]:
        raise ValueError(
            f"MG/EG mismatch for {payload['fen']}: ({mg}, {eg}) vs ({payload['mg']}, {payload['eg']})"
        )

    for name, term in terms.items():
        if term["net"] != [
            w - b for w, b in zip(term["white"], term["black"], strict=True)
        ]:
            raise ValueError(f"Incorrect net for {name}")
    if payload["sideToMove"] not in ("white", "black") or payload["tempo"] != (
        14 if payload["sideToMove"] == "white" else -14
    ):
        raise ValueError("Invalid side or signed tempo")
    for side in ("white", "black"):
        pawn_sum = [
            sum(
                terms[sub][side][k]
                for sub in (
                    "doubledPawns",
                    "isolatedPawns",
                    "passedPawns",
                    "connectedPawns",
                )
            )
            for k in (0, 1)
        ]
        if pawn_sum != terms["pawns"][side]:
            raise ValueError(f"Pawn subterms for {side} do not sum to pawns bucket")
        piece_sum = [
            sum(
                terms[sub][side][k]
                for sub in (
                    "bishopPair",
                    "rookOpenFile",
                    "rookSemiOpenFile",
                    "rookSeventh",
                )
            )
            for k in (0, 1)
        ]
        if piece_sum != terms["pieces"][side]:
            raise ValueError(f"Piece subterms for {side} do not sum to pieces bucket")
        king_sum = [
            sum(terms[sub][side][k] for sub in ("kingShelter", "kingAttacks"))
            for k in (0, 1)
        ]
        if king_sum != terms["king"][side]:
            raise ValueError(f"King subterms for {side} do not sum to king bucket")

    phase = payload["phase"]
    max_phase = payload["maxPhase"]
    scale = payload["scale"]
    if max_phase != 24 or not 0 <= phase <= max_phase or scale not in (0, 16, 32, 64):
        raise ValueError("Invalid phase or scale")
    scaled_eg = int((eg * scale) / 64)
    if scaled_eg != payload["scaledEg"]:
        raise ValueError(f"Scaled EG mismatch: {scaled_eg} vs {payload['scaledEg']}")
    num = mg * phase + scaled_eg * (max_phase - phase)
    white_total = int(num / max_phase)
    if white_total != payload["whiteTotal"]:
        raise ValueError(
            f"White tapered total mismatch: {white_total} vs {payload['whiteTotal']}"
        )
    expected_stm = (
        white_total if payload["sideToMove"] == "white" else -white_total
    ) + abs(payload["tempo"])
    if expected_stm != payload["sideToMoveEval"]:
        raise ValueError(
            f"Side-to-move eval mismatch: {expected_stm} vs {payload['sideToMoveEval']}"
        )


def verify_mirror(expected_fen: str, orig: dict, flipped: dict) -> None:
    """Derive the expected flip from the input, independently of UCI output."""
    board, turn, rights, ep, half, full = expected_fen.split()
    ranks = "/".join(reversed(board.swapcase().split("/")))
    castling = "".join(c for c in "KQkq" if c in rights.swapcase()) or "-"
    target = "-" if ep == "-" else f"{ep[0]}{9 - int(ep[1])}"
    other = "b" if turn == "w" else "w"
    mirrored = f"{ranks} {other} {castling} {target} {half} {full}"
    sides = {"w": "white", "b": "black"}
    if orig["fen"] != expected_fen or flipped["fen"] != mirrored:
        raise ValueError("Unexpected original or mirrored FEN")
    if orig["sideToMove"] != sides[turn] or flipped["sideToMove"] != sides[other]:
        raise ValueError("Side to move disagrees with FEN")
    if orig["phase"] != flipped["phase"] or (
        orig["eg"] != 0 and orig["scale"] != flipped["scale"]
    ):
        raise ValueError("Mirrored phase or scale mismatch")
    if orig["terms"].keys() != flipped["terms"].keys():
        raise ValueError("Mirrored term names differ")
    for name, term in orig["terms"].items():
        mirror = flipped["terms"][name]
        if term["white"] != mirror["black"] or term["black"] != mirror["white"]:
            raise ValueError(f"Mirrored contributions differ for {name}")


def audit_binary(binary: Path, timeout: float = 20.0) -> dict:
    if not binary.is_file():
        raise ValueError(f"Binary not found: {binary}")
    commands = [
        "uci",
        "setoption name OwnBook value false",
        "isready",
        "compiler",
        "audit",
        "export_net",
    ]
    for _, pos_cmd in REPRESENTATIVE_EVAL_COMMANDS:
        commands.extend([pos_cmd, "evaljson", "flip", "evaljson"])
    commands.append("quit")
    stdin_text = "\n".join(commands) + "\n"

    proc = subprocess.run(
        [str(binary)],
        input=stdin_text,
        text=True,
        capture_output=True,
        timeout=timeout,
        check=True,
    )
    lines = [line.strip() for line in proc.stdout.splitlines() if line.strip()]
    if "uciok" not in lines or "readyok" not in lines:
        raise ValueError("UCI handshake failed (missing uciok or readyok)")
    if not any(line.startswith("option name OwnBook type check ") for line in lines):
        raise ValueError("Missing OwnBook option")
    if any(
        re.match(r"option name (?:EvalFile|Use NNUE|SyzygyPath)", line, re.I)
        for line in lines
    ):
        raise ValueError("Unexpected external evaluation option")
    if not any("no neural network" in line.lower() for line in lines):
        raise ValueError("export_net did not confirm absence of neural network")

    audit_lines = [
        line
        for line in lines
        if line.startswith("{") and '"evalKind"' in line and '"neuralNetwork"' in line
    ]
    if len(audit_lines) != 1:
        raise ValueError(f"Expected 1 audit JSON line, got {len(audit_lines)}")
    build_audit = json.loads(audit_lines[0])
    if build_audit.get("evalKind") != "classical-only":
        raise ValueError(f"Non-classical evalKind: {build_audit.get('evalKind')!r}")
    if build_audit.get("neuralNetwork") is not False:
        raise ValueError("Binary reports neuralNetwork != false")
    if build_audit.get("externalMoveDelegation") is not False:
        raise ValueError("Binary reports externalMoveDelegation != false")
    if build_audit.get("networkLoading") is not False:
        raise ValueError("Binary reports networkLoading != false")
    if build_audit.get("tablebasePolicy") != "none-compiled (optional tb_probe unset)":
        raise ValueError("Unexpected tablebase policy")
    if build_audit.get("features") != "none":
        raise ValueError(
            f"Unexpected Cargo features enabled: {build_audit.get('features')!r}"
        )

    eval_lines = [
        line for line in lines if line.startswith("{") and '"sideToMoveEval"' in line
    ]
    expected_evals = len(REPRESENTATIVE_EVAL_COMMANDS) * 2
    if len(eval_lines) != expected_evals:
        raise ValueError(
            f"Expected {expected_evals} evaljson lines, got {len(eval_lines)}"
        )

    eval_records = []
    for idx, (label, command) in enumerate(REPRESENTATIVE_EVAL_COMMANDS):
        orig = json.loads(eval_lines[idx * 2])
        flipped = json.loads(eval_lines[idx * 2 + 1])
        expected = command.removeprefix("position fen ")
        if label == "startpos":
            expected = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
        verify_mirror(expected, orig, flipped)
        verify_eval_json_invariants(orig)
        verify_eval_json_invariants(flipped)
        if orig["sideToMoveEval"] != flipped["sideToMoveEval"]:
            raise ValueError(
                f"{label}: mirrored sideToMoveEval mismatch ({orig['sideToMoveEval']} vs {flipped['sideToMoveEval']})"
            )
        if orig["whiteTotal"] != -flipped["whiteTotal"]:
            raise ValueError(
                f"{label}: mirrored whiteTotal mismatch ({orig['whiteTotal']} vs {flipped['whiteTotal']})"
            )
        if orig["mg"] != -flipped["mg"] or orig["eg"] != -flipped["eg"]:
            raise ValueError(f"{label}: mirrored mg/eg mismatch")
        eval_records.append(
            {
                "label": label,
                "fen": orig["fen"],
                "whiteTotal": orig["whiteTotal"],
                "sideToMoveEval": orig["sideToMoveEval"],
                "phase": orig["phase"],
                "scale": orig["scale"],
            }
        )

    return {
        "binary_path": str(binary),
        "binary_sha256": sha256_file(binary),
        "build": build_audit,
        "representative_evals": eval_records,
    }


def run_audit(repo_root: Path, binary: Path | None = None) -> dict:
    engine_dir = repo_root / "engine"
    source_report = {
        "manifest": audit_manifest(engine_dir),
        "assets": audit_assets(engine_dir),
        "sources": audit_sources(engine_dir),
    }
    git_commit = "unknown"
    try:
        git_commit = subprocess.check_output(
            ["git", "-C", str(repo_root), "rev-parse", "HEAD"],
            text=True,
            stderr=subprocess.DEVNULL,
        ).strip()
    except Exception:
        pass

    report: dict = {
        "schema_version": 1,
        "status": "passed",
        "git_commit": git_commit,
        "source_audit": source_report,
        "coverage_limits": [
            "Regex/AST-free Rust source scan cannot detect obfuscated raw syscalls, inline assembly, or linker-injected objects.",
            "External UCI engine processes and Stockfish-based book pruning (scripts/make-book.py) live outside the rated search path; rated matches must keep OwnBook=false.",
            "Optional tb_probe hook in engine/src/search.rs defaults to None; manual review is required if tablebases are enabled.",
        ],
    }
    if binary is not None:
        report["binary_audit"] = audit_binary(binary)
    return report


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--repo-root", type=Path, default=Path(__file__).resolve().parent.parent
    )
    parser.add_argument(
        "--require-clean",
        action="store_true",
        help="Require a binary from this clean Git revision",
    )
    parser.add_argument(
        "--binary",
        type=Path,
        default=None,
        help="Optional compiled epsilon-engine binary to probe over UCI",
    )
    parser.add_argument(
        "--evidence-out",
        type=Path,
        default=None,
        help="Optional path to write JSON audit evidence",
    )
    args = parser.parse_args(argv)

    try:
        report = run_audit(args.repo_root, args.binary)
        if args.require_clean:
            build = report.get("binary_audit", {}).get("build", {})
            if (
                build.get("dirty") is not False
                or build.get("commit") != report["git_commit"]
                or report["git_commit"] == "unknown"
            ):
                raise ValueError(
                    "Expected a clean binary built from the audited commit"
                )
            subprocess.run(
                ["git", "-C", str(args.repo_root), "diff", "--quiet", "HEAD"],
                check=True,
            )
    except Exception as exc:
        print(f"CLASSICAL AUDIT FAILED: {exc}", file=sys.stderr)
        return 1

    rendered = json.dumps(report, indent=2) + "\n"
    if args.evidence_out is not None:
        args.evidence_out.parent.mkdir(parents=True, exist_ok=True)
        args.evidence_out.write_text(rendered, encoding="utf-8")
    print(
        f"Classical audit passed (commit {report['git_commit']}, {report['source_audit']['sources']['scanned_files']} Rust files checked)."
    )
    if "binary_audit" in report:
        ba = report["binary_audit"]
        print(
            f"Binary verified: sha256={ba['binary_sha256']} features={ba['build']['features']} commit={ba['build']['commit']}"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
