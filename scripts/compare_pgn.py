#!/usr/bin/env python3
"""Compare two engines from a PGN match and report score and approximate Elo delta."""

from __future__ import annotations

import math
import re
import sys
from pathlib import Path


def read_games(path: Path):
    tags: dict[str, str] = {}
    for raw in path.read_text(encoding="utf-8", errors="replace").splitlines():
        line = raw.strip()
        match = re.match(r'^\[(\w+) "((?:\\.|[^"])*)"\]$', line)
        if match:
            tags[match.group(1)] = match.group(2)
        elif tags and line and not line.startswith("[") and "Result" in tags:
            yield tags
            tags = {}


def main() -> int:
    if len(sys.argv) != 4:
        print(
            "Usage: compare_pgn.py MATCH.pgn CANDIDATE_NAME BASELINE_NAME",
            file=sys.stderr,
        )
        return 2
    path, candidate, baseline = Path(sys.argv[1]), sys.argv[2], sys.argv[3]
    scores: list[float] = []
    wins = draws = losses = 0
    outcomes = {"1-0": 1.0, "0-1": 0.0, "1/2-1/2": 0.5}
    for game in read_games(path):
        white, black, result = (
            game.get("White", ""),
            game.get("Black", ""),
            game.get("Result", "*"),
        )
        if result not in outcomes or {white, black} != {candidate, baseline}:
            continue
        score = outcomes[result]
        if white != candidate:
            score = 1.0 - score
        scores.append(score)
        if score == 1.0:
            wins += 1
        elif score == 0.5:
            draws += 1
        else:
            losses += 1

    n = len(scores)
    if n == 0:
        print("No completed, correctly tagged games found.")
        return 1
    p = sum(scores) / n
    # Binomial score approximation is deliberately conservative for all-draw
    # samples, where the empirical variance of half-points alone would be zero.
    bounded = min(max(p, 1e-6), 1 - 1e-6)
    se_p = math.sqrt(bounded * (1 - bounded) / n)
    elo = 400 * math.log10(bounded / (1 - bounded))
    se_elo = 400 / math.log(10) * se_p / (bounded * (1 - bounded))
    low, high = elo - 1.96 * se_elo, elo + 1.96 * se_elo

    print("## Engine strength comparison")
    print()
    print(f"- Candidate: **{candidate}**")
    print(f"- Baseline: **{baseline}**")
    print(f"- Games: **{n}**")
    print(f"- Candidate W/D/L: **{wins}/{draws}/{losses}**")
    print(f"- Score: **{100 * p:.1f}%**")
    print(
        f"- Approximate Elo difference: **{elo:+.0f}** (95% interval {low:+.0f} to {high:+.0f})"
    )
    print()
    print(
        "This is an internal paired-match estimate, not a published rating. Repeat with more games before treating small differences as meaningful."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
