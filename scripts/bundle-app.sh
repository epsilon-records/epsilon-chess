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
cp "$BIN" "$APP/Contents/MacOS/EpsilonChess"
RESOURCE_BUNDLE="$BIN_DIR/EpsilonChess_ChessCore.bundle"
test -d "$RESOURCE_BUNDLE"
cp -R "$RESOURCE_BUNDLE" "$APP/Contents/Resources/"

# A source revision mismatch invalidates the empirical model. Keep the app
# buildable while recalibration is pending, but never relabel old coefficients.
ENGINE_REVISION="$(git rev-parse HEAD:engine)"
CALIBRATION="$APP/Contents/Resources/EpsilonChess_ChessCore.bundle/accuracy-calibration.json"
python3 - "$CALIBRATION" "$ENGINE_REVISION" <<'PY'
import json
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
revision = sys.argv[2]
model = json.loads(path.read_text())
if model.get("schema_version") != 1 or model.get("status") not in {"calibrated", "pending"}:
    raise SystemExit("Unsupported accuracy calibration resource")
if model.get("engine_source_revision") != revision:
    previous = model.get("engine_source_revision")
    path.write_text(json.dumps({
        "schema_version": 1,
        "status": "pending",
        "engine_source_revision": revision,
        "previous_calibration_revision": previous,
        "reason": "Engine source changed; empirical recalibration required."
    }, indent=2) + "\n")
    print(f"::warning::Accuracy calibration unavailable for engine {revision}; scores remain disabled until recalibration.")
PY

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
scripts/build-rune.sh
mkdir -p "$APP/Contents/Frameworks"
RUNE="$APP/Contents/Frameworks/libepsilon_desktop.dylib"
cp desktop/target/release/libepsilon_desktop.dylib "$RUNE"
codesign --force --sign - "$RUNE"
HELPER="$APP/Contents/MacOS/epsilon-engine"
bash scripts/build-mac-uci.sh "$HELPER"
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
    name = "Epsilon Chess.app/Contents/Resources/EpsilonChess_ChessCore.bundle/accuracy-calibration.json"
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
