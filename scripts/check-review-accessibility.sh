#!/usr/bin/env bash
# Run on the disposable macOS runner after a debug build.
set -euo pipefail
work="$RUNNER_TEMP/review-accessibility"
mkdir -p "$work"
swiftc scripts/check-review-accessibility.swift -o "$work/check"
marker="$work/frame.txt"
EPSILON_CAPTURE_GM=keyboard EPSILON_CAPTURE_MARKER="$marker" EPSILON_CAPTURE_SIZE=960 .build/debug/EpsilonChess -gm.engineOnly NO &
pid=$!
trap 'kill "$pid" 2>/dev/null || true' EXIT
for _ in {1..30}; do
  if [[ -s "$marker" ]]; then break; fi
  kill -0 "$pid"
  sleep 1
done
test -s "$marker"
"$work/check" "$pid"
