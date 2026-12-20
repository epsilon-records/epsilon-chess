#!/usr/bin/env bash
# Wraps the release binary from `swift build -c release` in a macOS .app bundle,
# adds the app icon, signs it ad hoc and zips it to build/EpsilonChess.zip.
set -euo pipefail
cd "$(dirname "$0")/.."

# Build each slice independently so SwiftPM uses its normal resource layout.
export MACOSX_DEPLOYMENT_TARGET=14.0
slice() {
    local arch="$1" scratch=".build/mac-release-$1"
    swift build -c release --arch "$arch" --scratch-path "$scratch" --product EpsilonChess >&2 || return 1
    swift build -c release --arch "$arch" --scratch-path "$scratch" --show-bin-path
}
BIN_DIR="$(slice arm64)"
INTEL_DIR="$(slice x86_64)"
APP="build/Epsilon Chess.app"
# Screenshot builds label the app "development". The helper always reports
# Cargo's version, and any numeric release label must still match it.
ENGINE_VERSION="$(cargo metadata --manifest-path engine/Cargo.toml --locked --no-deps --format-version 1 |
    python3 -c 'import json, sys
print(next(p["version"] for p in json.load(sys.stdin)["packages"] if p["name"] == "epsilon-engine"))')"
VERSION="${VERSION:-$ENGINE_VERSION}"
if [[ "$VERSION" != development && "$VERSION" != "$ENGINE_VERSION" ]]; then
    echo "App version $VERSION does not match engine version $ENGINE_VERSION" >&2
    exit 1
fi
BUILD="${BUILD:-1}"

rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create "$BIN_DIR/EpsilonChess" "$INTEL_DIR/EpsilonChess" -output "$APP/Contents/MacOS/EpsilonChess"
RESOURCE_BUNDLE="$BIN_DIR/EpsilonChess_ChessCore.bundle"
test -d "$RESOURCE_BUNDLE"
cp -R "$RESOURCE_BUNDLE" "$APP/Contents/Resources/"

# A source revision mismatch invalidates the empirical model. Keep the app
# buildable while recalibration is pending, but never relabel old coefficients.
ENGINE_REVISION="$(git rev-parse HEAD:engine)"
CORE_RESOURCES="$APP/Contents/Resources/EpsilonChess_ChessCore.bundle"
# SwiftPM can emit either a flat bundle or a macOS Contents/Resources layout.
if [[ -d "$CORE_RESOURCES/Contents/Resources" ]]; then
    CORE_RESOURCES="$CORE_RESOURCES/Contents/Resources"
fi
CALIBRATION="$CORE_RESOURCES/accuracy-calibration.json"
if [[ ! -f "$CALIBRATION" ]]; then
    echo "Missing calibration in $CORE_RESOURCES" >&2
    find "$RESOURCE_BUNDLE" -type f >&2
    exit 1
fi
python3 scripts/bundle_calibration.py "$CALIBRATION" "$ENGINE_REVISION"

# Include the same privacy declarations as the Xcode target before signing.
plutil -lint Resources/PrivacyInfo.xcprivacy
cp Resources/PrivacyInfo.xcprivacy "$APP/Contents/Resources/"

# App icon: every size macOS asks for, from the 1024 px master in Resources.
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
HELPER="$APP/Contents/MacOS/epsilon-engine"
if [[ "${1:-}" == --use-built-helper ]]; then
    cp dist/epsilon-engine-macos-universal "$HELPER"
else
    bash scripts/build-mac-uci.sh "$HELPER"
fi
codesign --force --sign - "$HELPER"
codesign --force --sign - "$APP"
ditto -c -k --keepParent "$APP" build/EpsilonChess.zip
APP_REVISION="$(/usr/libexec/PlistBuddy -c "Print :EpsilonEngineSourceRevision" "$APP/Contents/Info.plist")"
test "$APP_REVISION" = "$ENGINE_REVISION"
# Verify the actual packaged resource without grep -q/pipefail SIGPIPE races.
python3 - "$CALIBRATION" "$ENGINE_REVISION" <<'PY'
import json
import pathlib
import sys
import zipfile

path = pathlib.Path(sys.argv[1])
revision = sys.argv[2]
with zipfile.ZipFile("build/EpsilonChess.zip") as archive:
    name = path.relative_to("build").as_posix()
    for track in ("quiet-files.wav", "laugh.wav", "applause.wav"):
        if archive.read(name.rsplit("/", 1)[0] + "/" + track) != (path.parent / track).read_bytes():
            raise SystemExit(f"Packaged audio differs from signed app resource: {track}")
    packaged = archive.read(name)
    if packaged != path.read_bytes():
        raise SystemExit("Packaged accuracy resource differs from signed app resource")
    model = json.loads(packaged)
    if model.get("engine_source_revision") != revision:
        raise SystemExit("Packaged accuracy resource revision mismatch")
    if model.get("status") == "pending" and model.get("expected_score_slope_per_cp") is not None:
        raise SystemExit("Pending calibration must not contain fitted coefficients")
    print("Verified packaged accuracy calibration:", model.get("status"))
PY
python3 scripts/verify-mac-zip.py build/EpsilonChess.zip "$ENGINE_VERSION"
echo "Built $APP with ChessCore resources verified in ZIP"
