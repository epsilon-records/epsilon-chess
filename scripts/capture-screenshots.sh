#!/usr/bin/env bash
# Build and capture genuine macOS, iPhone, and iPad application screenshots.
set -euo pipefail
cd "$(dirname "$0")/.."

OUT="docs/screenshots"
mkdir -p "$OUT"
rm -f "$OUT"/*.png

echo "::group::Build and capture macOS"
scripts/build-engine.sh
VERSION=development BUILD=1 scripts/bundle-app.sh
APP="$PWD/build/Epsilon Chess.app"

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
sleep 8
screencapture -x "$OUT/macos-main.png"
osascript -e 'tell application "System Events" to tell process "Epsilon Chess" to set frontmost to true' || true
sleep 2
screencapture -x "$OUT/macos-main.png"
killall EpsilonChess 2>/dev/null || true
echo "::endgroup::"

echo "::group::Build iOS Simulator app"
brew list xcodegen >/dev/null 2>&1 || brew install xcodegen
bash scripts/prepare-ios-assets.sh
xcodegen generate
DERIVED="$PWD/build/SimulatorDerivedData"
xcodebuild -project EpsilonChess.xcodeproj \
  -scheme EpsilonChess-iOS \
  -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$DERIVED" \
  CODE_SIGNING_ALLOWED=NO build
APP_IOS="$DERIVED/Build/Products/Debug-iphonesimulator/Epsilon Chess.app"
test -d "$APP_IOS"
echo "::endgroup::"

capture_simulator() {
  local device_name="$1"
  local output="$2"
  local udid
  udid="$(xcrun simctl list devices available | grep -F "$device_name (" | head -n 1 | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/')"
  if [[ -z "$udid" ]]; then
    echo "Simulator not found: $device_name" >&2
    xcrun simctl list devices available
    exit 1
  fi
  xcrun simctl boot "$udid" 2>/dev/null || true
  xcrun simctl bootstatus "$udid" -b
  xcrun simctl status_bar "$udid" override --time "9:41" --dataNetwork wifi --wifiMode active --wifiBars 3 --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100
  xcrun simctl install "$udid" "$APP_IOS"
  xcrun simctl launch "$udid" com.epsilonrecords.chess.ios
  sleep 12
  xcrun simctl io "$udid" screenshot "$OUT/$output"
  xcrun simctl shutdown "$udid"
}

echo "::group::Capture iPhone"
capture_simulator "iPhone 16 Pro" "iphone-main.png"
echo "::endgroup::"

echo "::group::Capture iPad"
capture_simulator "iPad Pro 13-inch (M4)" "ipad-main.png"
echo "::endgroup::"

echo "Captured screenshots:"
ls -lh "$OUT"/*.png
