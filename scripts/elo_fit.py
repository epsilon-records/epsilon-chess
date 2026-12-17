#!/usr/bin/env python3
"""Estimate Epsilon Chess's Elo from games against Elo-limited Stockfish.

Reads PGN files, counts Epsilon's score against each opponent whose name is
"SF<elo>", fits one rating by maximum likelihood (logistic Elo model) and gives
a 95% interval from the likelihood ratio. Prints Markdown.

Usage: elo_fit.py games/*.pgn
"""
import math
import re
import sys
from collections import defaultdict

HERO = "Epsilon"


def games(path):
    tags = {}
    for line in open(path, encoding="utf-8", errors="replace"):
        m = re.match(r'\[(\w+) "(.*)"\]', line.strip())
        if m:
            tags[m.group(1)] = m.group(2)
        elif tags and line.strip() and not line.startswith("["):
            if "Result" in tags:
                yield tags
                tags = {}


def main(paths):
    # opponent elo -> [score, games]
    table = defaultdict(lambda: [0.0, 0])
    for path in paths:
        for g in games(path):
            white, black, result = g.get("White", ""), g.get("Black", ""), g.get("Result", "*")
            if result == "*" or HERO not in (white, black):
                continue
            opponent = black if white == HERO else white
            m = re.match(r"SF(\d+)", opponent)
            if not m:
                continue
            points = {"1-0": 1.0, "0-1": 0.0, "1/2-1/2": 0.5}[result]
            if white != HERO:
                points = 1 - points
            row = table[int(m.group(1))]
            row[0] += points
            row[1] += 1

    if not table:
        print("No finished games found.")
        return

    def loglik(r):
        total = 0.0
        for elo, (score, n) in table.items():
            p = 1 / (1 + 10 ** ((elo - r) / 400))
            p = min(max(p, 1e-12), 1 - 1e-12)
            total += score * math.log(p) + (n - score) * math.log(1 - p)
        return total

    grid = [x / 2 for x in range(-2000, 12001)]  # -1000..6000, not capped by the strongest anchor
    values = [loglik(r) for r in grid]
    best_i = max(range(len(grid)), key=values.__getitem__)
    best = grid[best_i]
    cut = values[best_i] - 1.92  # chi-square(1) 95% / 2
    inside = [r for r, v in zip(grid, values) if v >= cut]
    low, high = inside[0], inside[-1]

    print("## Epsilon Chess Elo estimate\n")
    print("| Opponent | Games | Score | % |")
    print("|---|---:|---:|---:|")
    for elo in sorted(table):
        score, n = table[elo]
        print(f"| Stockfish UCI_Elo {elo} | {n} | {score:g} | {100 * score / n:.0f}% |")
    games_total = sum(n for _, n in table.values())
    print()
    edge = ""
    if best <= min(table) - 400 or best == grid[0]:
        edge = " (below the weakest opponent: the number is an upper bound at best; add a weaker anchor)"
    elif best >= max(table) + 400 or best == grid[-1]:
        edge = " (above the strongest opponent: add a stronger anchor)"
    total_score = sum(score for score, _ in table.values())
    if total_score == games_total:
        print(f"**One-sided lower bound: {low:.0f} Elo** (likelihood interval, {games_total} games; no finite maximum-likelihood estimate). Add stronger anchors.\n")
    elif total_score == 0:
        print(f"**One-sided upper bound: {high:.0f} Elo** (likelihood interval, {games_total} games; no finite maximum-likelihood estimate). Add weaker anchors.\n")
    else:
        print(f"**Estimate: {best:.0f} Elo** (95% interval {low:.0f}–{high:.0f}, {games_total} games){edge}\n")
    print("Ratings are on Stockfish's UCI_Elo scale, which Stockfish calibrated at longer time "
          "controls; treat the figure as approximate, and compare runs at the same settings.")


if __name__ == "__main__":
    main(sys.argv[1:])
