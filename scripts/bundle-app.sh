#!/usr/bin/env bash
# Wraps the release binary from `swift build -c release` in a macOS .app bundle,
# signs it ad hoc and zips it to build/ProcedureChess.zip.
set -euo pipefail
cd "$(dirname "$0")/.."

# Build first: --show-bin-path only prints the directory, so without this a clean
# checkout has no binary and a dirty one would package a stale build.
swift build -c release --product ProcedureChess
BIN="$(swift build -c release --show-bin-path)/ProcedureChess"
APP="build/ProcedureChess.app"
# Version shown in Finder and About; the release workflow passes the tag (v1.2.3 -> 1.2.3).
VERSION="${VERSION:-1.0.0}"
BUILD="${BUILD:-1}"

rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/ProcedureChess"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Procedure Chess</string>
    <key>CFBundleDisplayName</key><string>Procedure Chess</string>
    <key>CFBundleIdentifier</key><string>com.natehouk.procedurechess</string>
    <key>CFBundleExecutable</key><string>ProcedureChess</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${BUILD}</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.board-games</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP"
ditto -c -k --keepParent "$APP" build/ProcedureChess.zip
echo "Built $APP"
