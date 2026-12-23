#!/usr/bin/env python3
"""Reject unsupported Stockfish strength anchors before playing."""

import re
import subprocess
import sys


def bounds(binary):
    result = subprocess.run(
        [binary],
        input="uci\nquit\n",
        text=True,
        capture_output=True,
        timeout=20,
        check=True,
    )
    match = re.search(
        r"^option name UCI_Elo type spin default \d+ min (\d+) max (\d+)\s*$",
        result.stdout,
        re.MULTILINE,
    )
    if not match or "option name UCI_LimitStrength type check" not in result.stdout:
        raise SystemExit("Opponent does not advertise UCI strength limits")
    return tuple(map(int, match.groups()))


def validate(binary, requested):
    low, high = bounds(binary)
    if any(not re.fullmatch(r"[1-9][0-9]*", x) for x in requested.split()):
        raise SystemExit("Expected space-separated positive integer levels")
    levels = [int(x) for x in requested.split()]
    if (
        not levels
        or len(set(levels)) != len(levels)
        or any(x < low or x > high for x in levels)
    ):
        raise SystemExit(f"Invalid anchors {levels}; opponent supports {low}–{high}")
    return {"min": low, "max": high, "settings": levels}


def main():
    if len(sys.argv) != 3:
        raise SystemExit("usage: check_elo_anchors.py STOCKFISH 'LEVELS'")
    limits = validate(*sys.argv[1:])
    levels, low, high = limits["settings"], limits["min"], limits["max"]
    print(f"Validated anchors {levels} against Stockfish range {low}–{high}")


if __name__ == "__main__":
    main()
