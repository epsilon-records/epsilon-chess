#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/game-window"
mkdir -p "$out"
swift scripts/prepare-capture-display.swift
sleep 2
for width in 1240 960; do
  marker="$out/$width-frame.txt"
  EPSILON_CAPTURE_MARKER="$marker" EPSILON_CAPTURE_SIZE="$width" .build/debug/EpsilonChess &
  pid=$!
  trap 'kill "$pid" 2>/dev/null || true' EXIT
  for _ in {1..30}; do
    if [[ -s "$marker" ]]; then break; fi
    sleep 1
  done
  read -r window region fits < "$marker"
  echo "Window $window at $region, fits display: $fits"
  screencapture -x -o -l "$window" "$out/$width-game.png"
  sleep 5
  if [[ "$fits" == true ]]; then
    screencapture -x -R "$region" "$out/$width-menu.png"
  else
    echo "::warning::Display too small for menu overlay. Saving desktop separately."
    screencapture -x "$out/$width-menu-desktop.png"
  fi
  kill "$pid"
  wait "$pid" || true
  trap - EXIT
  height=820
  if [[ "$width" == 960 ]]; then height=700; fi
  [[ "$region" == *",$width,$height" ]] || { echo "Unexpected frame $region"; exit 1; }
done
