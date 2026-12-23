#!/usr/bin/env python3
"""Fit Epsilon Engine's expected-score curve to public Lichess rapid games.

The output is a calibration artifact, not a Chess.com/Lichess accuracy replica.
It fits P(score >= draw) as a logistic function of Epsilon Engine's centipawn
score from the side-to-move perspective. Games are split by game ID, never by
position, to keep the validation set independent.
"""

from __future__ import annotations

import argparse
import hashlib
import io
import json
import math
import random
import subprocess
import sys
from pathlib import Path
from typing import TYPE_CHECKING, Optional

if TYPE_CHECKING:
    import chess


def sigmoid(k: float, cp: int) -> float:
    x = max(-1000, min(1000, cp)) * k
    if x >= 0:
        return 1.0 / (1.0 + math.exp(-x))
    ex = math.exp(x)
    return ex / (1.0 + ex)


def move_accuracy(k: float, before_cp: int, after_cp_for_opponent: int) -> float:
    """Expected-score retention for the mover, using consecutive side-to-move evals."""
    before = sigmoid(k, before_cp)
    after_for_mover = 1.0 - sigmoid(k, after_cp_for_opponent)
    return max(0.0, min(100.0, 100.0 * min(1.0, after_for_mover / before)))


def game_accuracy(move_scores: list[float]) -> Optional[float]:
    """Harmonic mean; no score is returned when there are no rated moves."""
    valid = [score for score in move_scores if math.isfinite(score) and score > 0.0]
    if not valid:
        return None
    return len(valid) / sum(1.0 / score for score in valid)


def log_loss(k: float, samples: list[tuple[int, float]]) -> float:
    total = 0.0
    for cp, target in samples:
        p = min(1.0 - 1e-12, max(1e-12, sigmoid(k, cp)))
        total -= target * math.log(p) + (1.0 - target) * math.log1p(-p)
    return total / max(1, len(samples))


def fit_slope(samples: list[tuple[int, float]]) -> float:
    """Golden-section minimization over a positive centipawn logistic slope."""
    left, right = 0.00005, 0.03
    ratio = (math.sqrt(5.0) - 1.0) / 2.0
    x1 = right - ratio * (right - left)
    x2 = left + ratio * (right - left)
    f1, f2 = log_loss(x1, samples), log_loss(x2, samples)
    for _ in range(120):
        if f1 <= f2:
            right, x2, f2 = x2, x1, f1
            x1 = right - ratio * (right - left)
            f1 = log_loss(x1, samples)
        else:
            left, x1, f1 = x1, x2, f2
            x2 = left + ratio * (right - left)
            f2 = log_loss(x2, samples)
    return (left + right) / 2.0


def rapid_game(game: chess.pgn.Game, min_rating: int, max_rating: int) -> bool:
    headers = game.headers
    if headers.get("Result") not in {"1-0", "0-1", "1/2-1/2"}:
        return False
    if headers.get("Variant", "Standard").lower() != "standard":
        return False
    try:
        white, black = (
            int(headers.get("WhiteElo", "0")),
            int(headers.get("BlackElo", "0")),
        )
        tc = headers.get("TimeControl", "").split("+", 1)
        base = int(tc[0])
        increment = int(tc[1]) if len(tc) > 1 else 0
    except (ValueError, TypeError):
        return False
    return (
        min_rating <= white <= max_rating
        and min_rating <= black <= max_rating
        and 600 <= base <= 1800
        and base + increment * 40 <= 3600
    )


def game_positions(game: chess.pgn.Game, count: int) -> list[tuple[str, float]]:
    import chess

    moves = list(game.mainline_moves())
    if len(moves) < 20:
        return []
    result = game.headers["Result"]
    white_score = {"1-0": 1.0, "1/2-1/2": 0.5, "0-1": 0.0}[result]
    low, high = 12, min(len(moves) - 2, 70)
    if high < low:
        return []
    plies = sorted(
        set(round(low + i * (high - low) / max(1, count - 1)) for i in range(count))
    )
    board = game.board()
    start_fen = board.fen()
    wanted = set(plies)
    rows: list[tuple[str, float]] = []
    for ply in range(high + 1):
        if ply in wanted:
            target = white_score if board.turn == chess.WHITE else 1.0 - white_score
            prefix = " ".join(move.uci() for move in moves[:ply])
            position_command = f"fen {start_fen}" + (
                f" moves {prefix}" if prefix else ""
            )
            rows.append((position_command, target))
        if ply < len(moves):
            board.push(moves[ply])
    return rows


class ProcedureEngine:
    """Persistent wrapper around the exact ProcedureEngine path used by Game Analysis."""

    def __init__(self, path: str, depth: int):
        self.proc = subprocess.Popen(
            [path, str(depth)],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            bufsize=1,
        )

    def evaluate(self, position_command: str) -> Optional[int]:
        assert self.proc.stdin and self.proc.stdout
        self.proc.stdin.write(position_command + "\n")
        self.proc.stdin.flush()
        result = self.proc.stdout.readline().strip()
        if not result:
            raise RuntimeError(
                "Calibration evaluator exited before returning a position score."
            )
        return app_evaluation_centipawns(result)

    def close(self) -> None:
        if self.proc.poll() is None:
            if self.proc.stdin:
                self.proc.stdin.close()
            self.proc.wait(timeout=10)


def app_evaluation_centipawns(evaluation: Optional[str]) -> Optional[int]:
    """Mirror GameModel.numericEvaluation and its one-decimal pawn formatting."""
    if evaluation is None or "mate" in evaluation.lower():
        return None
    try:
        return int(round(float(evaluation.strip().replace("+", "")) * 100))
    except ValueError:
        return None


def read_games(
    path: Path, args: argparse.Namespace
) -> list[tuple[str, list[tuple[str, float]]]]:
    import chess.pgn
    import zstandard

    rng = random.Random(args.seed)
    reservoir: list[tuple[str, list[tuple[str, float]]]] = []
    scanned = accepted = 0
    with path.open("rb") as raw:
        reader = zstandard.ZstdDecompressor().stream_reader(raw)
        text = io.TextIOWrapper(reader, encoding="utf-8", errors="replace")
        while scanned < args.max_games_scanned:
            game = chess.pgn.read_game(text)
            if game is None:
                break
            scanned += 1
            if not rapid_game(game, args.min_rating, args.max_rating):
                continue
            positions = game_positions(game, args.positions_per_game)
            if not positions:
                continue
            gid = (
                game.headers.get("Site", "")
                or hashlib.sha256(str(game.headers).encode("utf-8")).hexdigest()
            )
            item = (gid, positions)
            accepted += 1
            if len(reservoir) < args.sample_games:
                reservoir.append(item)
            else:
                index = rng.randrange(accepted)
                if index < args.sample_games:
                    reservoir[index] = item
    if len(reservoir) < 100:
        raise RuntimeError(
            f"Only {len(reservoir)} eligible games found; need at least 100."
        )
    print(
        f"Scanned {scanned} games; retained {len(reservoir)} of {accepted} eligible rapid games."
    )
    return reservoir


def brier(k: float, samples: list[tuple[int, float]]) -> float:
    return sum((sigmoid(k, cp) - target) ** 2 for cp, target in samples) / max(
        1, len(samples)
    )


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--pgn-zst", required=True, type=Path)
    parser.add_argument("--engine", required=True)
    parser.add_argument("--dataset-url", default=None)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--sample-games", type=int, default=500)
    parser.add_argument("--positions-per-game", type=int, default=8)
    parser.add_argument("--max-games-scanned", type=int, default=1_000_000)
    parser.add_argument("--min-rating", type=int, default=1800)
    parser.add_argument("--max-rating", type=int, default=2500)
    parser.add_argument("--depth", type=int, default=8)
    parser.add_argument("--seed", type=int, default=20261216)
    args = parser.parse_args()

    games = read_games(args.pgn_zst, args)
    engine = ProcedureEngine(args.engine, args.depth)
    samples: list[tuple[str, Optional[int], float]] = []
    try:
        total = sum(len(positions) for _, positions in games)
        for index, (gid, positions) in enumerate(games, 1):
            for fen, target in positions:
                samples.append((gid, engine.evaluate(fen), target))
            if index % 25 == 0:
                print(
                    f"Evaluated {index}/{len(games)} games ({len(samples)}/{total} positions).",
                    flush=True,
                )
    finally:
        engine.close()

    train = [
        (cp, target)
        for gid, cp, target in samples
        if cp is not None
        and int(hashlib.sha256(gid.encode()).hexdigest()[:8], 16) % 5 != 0
    ]
    test = [
        (cp, target)
        for gid, cp, target in samples
        if cp is not None
        and int(hashlib.sha256(gid.encode()).hexdigest()[:8], 16) % 5 == 0
    ]
    if len(train) < 500 or len(test) < 100:
        raise RuntimeError("Insufficient independent train/validation positions.")
    k = fit_slope(train)
    baseline = sum(target for _, target in train) / len(train)
    baseline_test_brier = sum((baseline - target) ** 2 for _, target in test) / len(
        test
    )
    result = {
        "schema_version": 1,
        "status": "calibrated",
        "model": "logistic_expected_score",
        "expected_score_slope_per_cp": k,
        "centipawn_clamp": 1000,
        "engine": "Epsilon Engine",
        "engine_source_revision": subprocess.check_output(
            ["git", "rev-parse", "HEAD:engine"], text=True
        ).strip(),
        "engine_depth": args.depth,
        "dataset_url": args.dataset_url
        or f"https://database.lichess.org/standard/{args.pgn_zst.name}",
        "dataset": "Lichess standard rated rapid games (public monthly PGN export, CC0)",
        "dataset_file": args.pgn_zst.name,
        "dataset_prefix_bytes": args.pgn_zst.stat().st_size,
        "dataset_scan_limit_games": args.max_games_scanned,
        "dataset_sha256": sha256_file(args.pgn_zst),
        "seed": args.seed,
        "sample_games": len(games),
        "sample_positions": len(samples),
        "numeric_positions": sum(cp is not None for _, cp, _ in samples),
        "mate_or_unrated_positions": sum(cp is None for _, cp, _ in samples),
        "evaluation_source": "ProcedureEngine::decide via epsilon-calibration; same fixed-depth path and numeric filtering as Game Analysis",
        "train_positions": len(train),
        "validation_positions": len(test),
        "train_log_loss": log_loss(k, train),
        "validation_log_loss": log_loss(k, test),
        "validation_brier": brier(k, test),
        "validation_baseline_brier": baseline_test_brier,
        "rating_range": [args.min_rating, args.max_rating],
        "time_control": "rapid, base 600-1800 seconds",
        "method": "Fit expected score from side-to-move Epsilon Engine cp evaluations to game outcomes; split by game ID.",
    }
    if result["validation_brier"] >= baseline_test_brier:
        raise RuntimeError(
            "Calibration did not beat the validation-set constant baseline."
        )
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(result, indent=2))
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:
        print(f"calibration failed: {exc}", file=sys.stderr)
        raise
