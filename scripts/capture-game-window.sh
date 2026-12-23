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

swiftc scripts/check-review-accessibility.swift -o "$RUNNER_TEMP/check-match"
for sample in 1240 960 960-light 1240-dark reasoning reasoning-white gm-light gm-dark 960-3d 1240-3d; do
  width="$sample"
  reasoning=0
  gm=0
  review=0
  if [[ "$sample" == 960-light ]]; then
    width=960
    review=1
  fi
  if [[ "$sample" == 1240-dark ]]; then
    width=1240
    review=1
  fi
  threeD=0
  if [[ "$sample" == *-3d ]]; then
    width="${sample%-3d}"
    threeD=1
  fi
  if [[ "$sample" == gm-light ]]; then
    width=1240
    gm=1
  fi
  if [[ "$sample" == gm-dark ]]; then
    width=960
    gm=1
  fi
  if [[ "$sample" == reasoning ]]; then
    width=1240
    reasoning=1
  fi
  if [[ "$sample" == reasoning-white ]]; then
    width=960
    reasoning=1
  fi
  height=820
  if [[ "$width" == 960 ]]; then height=700; fi
  if [[ -n "${EPSILON_CAPTURE_FAN:-}" ]]; then
    sample="captures-$EPSILON_CAPTURE_FAN-$width"
    if [[ "${EPSILON_CAPTURE_TALL:-}" == 1 ]]; then
      if [[ "$width" != 960 ]]; then continue; fi
      height=820
      sample="$sample-tall"
    fi
    if [[ -n "${EPSILON_CAPTURE_VIEW:-}" ]]; then sample="$sample-$EPSILON_CAPTURE_VIEW"; fi
  elif [[ "${EPSILON_CAPTURE_OVERFLOW:-}" == 1 ]]; then
    if [[ "$width" == 1240 ]]; then sample=overflow-wide; else sample=overflow; fi
  fi
  marker="$out/$sample-frame.txt"
  EPSILON_CAPTURE_REVIEW="$review" EPSILON_CAPTURE_3D="$threeD" EPSILON_CAPTURE_GM="$gm" EPSILON_CAPTURE_REASONING="$reasoning" EPSILON_CAPTURE_MARKER="$marker" EPSILON_CAPTURE_SIZE="$width" .build/debug/EpsilonChess &
  pid=$!
  trap 'kill "$pid" 2>/dev/null || true' EXIT
  for _ in {1..30}; do
    if [[ -s "$marker" ]]; then break; fi
    kill -0 "$pid"
    sleep 1
  done
  read -r window region fits <"$marker"
  echo "Window $window at $region, fits display: $fits"
  [[ "$region" == *",$width,$height" && "$fits" == true ]] || {
    echo "::error::Unexpected or clipped frame $region"
    exit 1
  }
  cat "$marker.menus"
  for item in "File > New Game as White [@n]" "File > New Game as Black [\$@n]" \
    "File > Open PGN… [@o]" "File > Save PGN… [@s]" \
    "Edit > Copy FEN [\$@c]" "View > Flip Board [~@f]" "Edit > Undo Move [@z]" "Edit > Redo Move [\$@z]" \
    "Game > Commentary > Start GM Commentary" "Game > Commentary > Captions Only" "Game > Commentary > Stop" \
    "Game > Previous Move [@f702]" "Game > Annotate" "Analysis > Hint [\$@h]" "Help > Epsilon Chess Help"; do
    grep -qxF "$item" "$marker.menus" || {
      echo "::error::Menu item missing: $item"; exit 1
    }
  done
  screencapture -x -o -l "$window" "$out/$sample-game.png"
  check_dimensions "$out/$sample-game.png"
  if [[ "$sample" == 1240 || "$sample" == 960 ]]; then
    EPSILON_MATCH_CAPTURE="$out/$sample" EPSILON_MATCH_REGION="$region" "$RUNNER_TEMP/check-match" "$pid"
  fi
  touch "$marker.open"
  for _ in {1..15}; do
    if [[ -f "$marker.tracking" ]]; then break; fi
    kill -0 "$pid"
    sleep 1
  done
  test -f "$marker.tracking"
  sleep 1
  screencapture -x -R "$region" "$out/$sample-menu.png"
  check_dimensions "$out/$sample-menu.png"
  kill "$pid"
  wait "$pid" || true
  trap - EXIT
  if [[ "$sample" == overflow || ("$sample" == captures-* && "$width" == 960) ]]; then break; fi
done
