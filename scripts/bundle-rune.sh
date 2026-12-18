#!/usr/bin/env bash
# Run after build-engine.sh and bundle-app.sh. Preserve the signed fallback.
set -euo pipefail
cd "$(dirname "$0")/.."
base="build/Epsilon Chess.app"
app="build/Epsilon Chess Rune.app"
test -x "$base/Contents/MacOS/EpsilonChess"
export MACOSX_DEPLOYMENT_TARGET=14.0
# Compile the Swift host before the longer Rust build.
swift build --scratch-path .build/rune -c release --product EpsilonChess -Xswiftc -DRUNE_DESKTOP
cargo build --manifest-path desktop/Cargo.toml --locked --release --target-dir desktop/target
bin="$(swift build --scratch-path .build/rune -c release --show-bin-path)"
if [[ -e "$app" ]]; then
    echo "Run scripts/bundle-app.sh first to refresh the fallback and build directory" >&2
    exit 1
fi
ditto "$base" "$app"
cp "$bin/EpsilonChess" "$app/Contents/MacOS/EpsilonChess"
mkdir -p "$app/Contents/Frameworks"
lib="$app/Contents/Frameworks/libepsilon_desktop.dylib"
cp desktop/target/release/libepsilon_desktop.dylib "$lib"
for key in CFBundleName CFBundleDisplayName; do
    plutil -replace "$key" -string "Epsilon Chess Rune" "$app/Contents/Info.plist"
done
codesign --force --sign - "$lib"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
codesign --verify --deep --strict "$base"
ditto -c -k --keepParent "$app" build/EpsilonChessRune.zip
