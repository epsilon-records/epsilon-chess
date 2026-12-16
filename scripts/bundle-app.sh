#!/usr/bin/env bash
# Wraps the release binary from `swift build -c release` in a macOS .app bundle,
# adds the app icon, signs it ad hoc and zips it to build/EpsilonChess.zip.
set -euo pipefail
cd "$(dirname "$0")/.."

# Build first: --show-bin-path only prints the directory, so without this a clean
# checkout has no binary and a dirty one would package a stale build.
swift build -c release --product EpsilonChess
BIN_DIR="$(swift build -c release --show-bin-path)"
BIN="$BIN_DIR/EpsilonChess"
APP="build/Epsilon Chess.app"
# Version shown in Finder and About; the release workflow passes the tag (v1.2.3 -> 1.2.3).
VERSION="${VERSION:-1.0.0}"
BUILD="${BUILD:-1}"

rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/EpsilonChess"
RESOURCE_BUNDLE="$BIN_DIR/EpsilonChess_ChessCore.bundle"
test -d "$RESOURCE_BUNDLE"
cp -R "$RESOURCE_BUNDLE" "$APP/Contents/Resources/"

# App icon: every size macOS asks for, from the 1024 px master (scripts/make-icon.py draws it).
ICONSET="build/AppIcon.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" Resources/AppIcon.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    sips -z "$((size * 2))" "$((size * 2))" Resources/AppIcon.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Epsilon Chess</string>
    <key>CFBundleDisplayName</key><string>Epsilon Chess</string>
    <key>CFBundleIdentifier</key><string>com.epsilonrecords.chess</string>
    <key>CFBundleExecutable</key><string>EpsilonChess</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${BUILD}</string>
    <key>EpsilonEngineSourceRevision</key><string>${EPSILON_ENGINE_SOURCE_REVISION:-$(git rev-parse HEAD:engine)}</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.board-games</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

plutil -lint "$APP/Contents/Info.plist"
test -s "$APP/Contents/Resources/AppIcon.icns"
codesign --force --deep --sign - "$APP"
ditto -c -k --keepParent "$APP" build/EpsilonChess.zip
unzip -l build/EpsilonChess.zip | grep -q "EpsilonChess_ChessCore.bundle"
unzip -l build/EpsilonChess.zip | grep -q "accuracy-calibration.json"
ENGINE_REVISION="$(git rev-parse HEAD:engine)"
APP_REVISION="$(/usr/libexec/PlistBuddy -c "Print :EpsilonEngineSourceRevision" "$APP/Contents/Info.plist")"
test "$APP_REVISION" = "$ENGINE_REVISION"
grep -q "\"engine_source_revision\": \"$ENGINE_REVISION\"" "$APP/Contents/Resources/EpsilonChess_ChessCore.bundle/accuracy-calibration.json"
echo "Built $APP with ChessCore resources verified in ZIP"
