#!/usr/bin/env bash
# Capture the existing signed app on a disposable hosted runner only.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "${CHECK_RUNNER:-}" == github-hosted && "${RUNNER_OS:-}" == macOS ]]

OUT="docs/screenshots"
mkdir -p "$OUT"
rm -f "$OUT/macos-main.png"

echo "::group::Capture macOS"
APP="$PWD/build/Epsilon Chess.app"
test -x "$APP/Contents/MacOS/EpsilonChess"

# Keep the macOS Dock out of the desktop capture. GitHub-hosted runners are
# disposable, so configure Dock auto-hide before launching the app.
defaults write com.apple.dock autohide -bool true
defaults write com.apple.dock autohide-delay -float 1000
defaults write com.apple.dock autohide-time-modifier -float 0
killall Dock 2>/dev/null || true
sleep 2

open -na "$APP"
for _ in $(seq 1 30); do
  if pgrep -f "$APP/Contents/MacOS/EpsilonChess" >/dev/null; then break; fi
  sleep 2
done
pgrep -f "$APP/Contents/MacOS/EpsilonChess" >/dev/null
sleep 8
screencapture -x "$OUT/macos-main.png"
osascript -e 'tell application "System Events" to tell process "Epsilon Chess" to set frontmost to true' || true
sleep 2
screencapture -x "$OUT/macos-main.png"
killall EpsilonChess 2>/dev/null || true
echo "::endgroup::"


echo "Captured screenshot:"
test -s "$OUT/macos-main.png"
ls -lh "$OUT/macos-main.png"
