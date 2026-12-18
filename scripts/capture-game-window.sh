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

for width in 1240 960; do
  height=820
  if [[ "$width" == 960 ]]; then height=700; fi
  marker="$out/$width-frame.txt"
  EPSILON_CAPTURE_MARKER="$marker" EPSILON_CAPTURE_SIZE="$width" .build/debug/EpsilonChess --swiftui &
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
  screencapture -x -o -l "$window" "$out/$width-game.png"
  check_dimensions "$out/$width-game.png"
  touch "$marker.open"
  for _ in {1..15}; do
    if [[ -f "$marker.tracking" ]]; then break; fi
    kill -0 "$pid"
    sleep 1
  done
  test -f "$marker.tracking"
  sleep 1
  screencapture -x -R "$region" "$out/$width-menu.png"
  check_dimensions "$out/$width-menu.png"
  kill "$pid"
  wait "$pid" || true
  trap - EXIT
done
