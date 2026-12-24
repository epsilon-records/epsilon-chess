#!/usr/bin/env python3
"""Screen nominal Stockfish settings. Usage: elo_fit.py games/*.pgn"""

import json
import math
import re
import sys
from collections import defaultdict
from pathlib import Path

HERO = "Epsilon"


def games(path):
    tags = {}
    for line in Path(path).read_text(encoding="utf-8", errors="replace").splitlines():
        m = re.match(r'\[(\w+) "(.*)"\]', line.strip())
        if m:
            tags[m.group(1)] = m.group(2)
        elif tags and line.strip() and not line.startswith("["):
            if "Result" in tags:
                yield tags
                tags = {}


def next_levels(center, radius, low, high):
    """Five distinct settings, shifting the whole window at a UCI boundary."""
    if high - low < 4:
        raise ValueError("Stockfish needs at least five distinct settings")
    step = min((high - low) // 4, max(100, 25 * math.ceil(radius / 50)))
    center = max(low + 2 * step, min(high - 2 * step, 25 * round(center / 25)))
    return [center + i * step for i in range(-2, 3)]


def main(paths):
    if not paths:
        raise SystemExit("Supply PGNs from one tournament directory")
    manifest = Path(paths[0]).with_name("metadata.json")
    metadata = json.loads(manifest.read_text()) if manifest.exists() else {}
    limits = metadata.get("uci_elo", {})
    settings = limits.get("settings", [])
    expected = metadata.get("games_per_level", 0)
    # Opponent -> wins, draws, losses, white games
    results = defaultdict(lambda: [0, 0, 0, 0])
    invalid = False
    for path in paths:
        if Path(path).parent != manifest.parent:
            raise SystemExit("Cannot combine tournament directories")
        for g in games(path):
            white, black = g.get("White"), g.get("Black")
            opponent = black if white == HERO else white
            match = re.fullmatch(r"SF([0-9]+)", opponent or "")
            outcome = {"1-0": 0, "1/2-1/2": 1, "0-1": 2}.get(g.get("Result"))
            if not match or HERO not in (white, black) or outcome is None:
                invalid = True
                continue
            row = results[int(match[1])]
            row[outcome if white == HERO else 2 - outcome] += 1
            row[3] += white == HERO

    print("## Nominal Stockfish UCI_Elo diagnostic (uncalibrated)")
    print("Settings are opponent controls, not measured ratings.\n")
    print("| Setting | Games | Epsilon W/D/L | Score |")
    print("|---|---:|---:|---:|")
    table = {}
    for elo, (wins, draws, losses, whites) in sorted(results.items()):
        n = wins + draws + losses
        score = wins + draws / 2
        table[elo] = score, n
        print(f"| {elo} | {n} | {wins}/{draws}/{losses} | {score:g} |")
        invalid |= n != expected or whites * 2 != n

    if (
        invalid
        or not table
        or sorted(table) != sorted(settings)
        or any(not limits["min"] <= x <= limits["max"] for x in table)
    ):
        print(
            "No fit. Missing or unsupported settings, incomplete games or uneven colors."
        )
        return
    total = sum(score for score, _ in table.values())
    if total in (0, sum(n for _, n in table.values())):
        print(
            "No finite fit. Sweep. Add", "stronger" if total else "weaker", "opponents."
        )
        # Extend past the swept extreme even for a very wide manual pool.
        middle = (min(table) + max(table)) / 2
        center = (
            max(middle + 100, max(table) - 100)
            if total
            else min(middle - 100, min(table) + 100)
        )
        return next_levels(center, 200, limits["min"], limits["max"])
    if len(table) < 2 or all(
        wins == losses == 0 for wins, _, losses, _ in results.values()
    ):
        print("No fit. Need multiple settings and decisive results.")
        return

    def loglik(r):
        total = 0.0
        for elo, (score, n) in table.items():
            p = 1 / (1 + 10 ** ((elo - r) / 400))
            p = min(max(p, 1e-12), 1 - 1e-12)
            total += score * math.log(p) + (n - score) * math.log(1 - p)
        return total

    grid = [
        x / 2 for x in range(-2000, 12001)
    ]  # -1000..6000, not capped by the strongest anchor
    values = [loglik(r) for r in grid]
    best_i = max(range(len(grid)), key=values.__getitem__)
    best = grid[best_i]
    cut = values[best_i] - 1.92  # chi-square(1) 95% / 2
    inside = [r for r, v in zip(grid, values, strict=True) if v >= cut]
    low, high = inside[0], inside[-1]

    if low <= min(table) or high >= max(table):
        print(
            "No estimate. Settings do not bracket the full model interval. Expand the pool."
        )
    else:
        print(
            f"Nominal fit {best:.0f} (approximate 95% profile interval {low:.0f}–{high:.0f})."
        )
        print(
            "Assumes independent games and exact settings. Excludes pairing and anchor uncertainty."
        )
    # Allow for rounding and leave space beyond both ends of a wide interval.
    return next_levels(
        best, max(best - low, high - best) + 25, limits["min"], limits["max"]
    )


if __name__ == "__main__":
    main(sys.argv[1:])
