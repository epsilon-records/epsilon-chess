#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/game-window"
mkdir -p "$out"

check_dimensions() {
  local dimensions
  dimensions=$(sips -g pixelWidth -g pixelHeight "$1" | awk '/pixelWidth:/ {w=$2} /pixelHeight:/ {print w "x" $2}')
  [[ "$dimensions" == "${width}x${height}" ]] || {
    echo "::error::Unexpected image size $dimensions for $1"
    exit 1
  }
}

for sample in 960-light 960-dark 1240-light 1240-dark; do
  width="${sample%-*}"
  threeD=1
  export EPSILON_CAPTURE_DARK=0
  if [[ "$sample" == *-dark ]]; then export EPSILON_CAPTURE_DARK=1; fi
  reasoning=0
  if [[ "$sample" == reasoning ]]; then width=1240; reasoning=1; fi
  if [[ "$sample" == reasoning-black ]]; then width=960; reasoning=1; fi
  height=820
  if [[ "$width" == 960 ]]; then height=700; fi
  marker="$out/$sample-frame.txt"
  EPSILON_CAPTURE_3D="$threeD" EPSILON_CAPTURE_REASONING="$reasoning" EPSILON_CAPTURE_MARKER="$marker" EPSILON_CAPTURE_SIZE="$width" .build/debug/EpsilonChess &
  pid=$!
  trap 'kill "$pid" 2>/dev/null || true' EXIT
  for _ in {1..30}; do
    if [[ -s "$marker" ]]; then break; fi
    kill -0 "$pid"
    sleep 1
  done
  read -r window region fits < "$marker"
  echo "Window $window at $region, fits display: $fits"
  [[ "$region" == *",$width,$height" && "$fits" == true ]] || {
    echo "::error::Unexpected or clipped frame $region"
    exit 1
  }
  screencapture -x -o -l "$window" "$out/$sample-game.png"
  check_dimensions "$out/$sample-game.png"
  kill "$pid"
  wait "$pid" || true
  trap - EXIT
done
