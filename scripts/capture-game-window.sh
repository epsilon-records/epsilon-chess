#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/game-window"
mkdir -p "$out"
for width in 1240 960; do
  marker="$out/$width-frame.txt"
  EPSILON_CAPTURE_MARKER="$marker" EPSILON_CAPTURE_SIZE="$width" .build/debug/EpsilonChess &
  pid=$!
  trap 'kill "$pid" 2>/dev/null || true' EXIT
  for _ in {1..30}; do
    if [[ -s "$marker" ]]; then break; fi
    sleep 1
  done
  cat "$marker"
  screencapture -x "$out/$width-game.png"
  sleep 5
  screencapture -x "$out/$width-menu.png"
  kill "$pid"
  wait "$pid" || true
  trap - EXIT
done
