#!/usr/bin/env bash
# Run after build-engine.sh and bundle-app.sh. Preserve the signed fallback.
set -euo pipefail
cd "$(dirname "$0")/.."
base="build/Epsilon Chess.app"
app="build/Epsilon Chess Rune.app"
test -x "$base/Contents/MacOS/EpsilonChess"
export MACOSX_DEPLOYMENT_TARGET=14.0
# Compile the Swift host before the longer Rust build.
swift_flags=(-Xswiftc -DRUNE_DESKTOP)
if [[ -f Sources/EpsilonChessApp/GameAudio.swift ]]; then
    swift_flags+=(-Xswiftc -DRUNE_GAME_AUDIO)
fi
swift build --scratch-path .build/rune -c release --product EpsilonChess "${swift_flags[@]}"
# In release mode Rune ignores --script/--tree unless explicitly enabled.
# Only the disposable CI package should accept automation.
set --
if [[ "${GITHUB_ACTIONS:-}" == true && "${RUNE_TEST_TOOLING:-}" == 1 ]]; then
    set -- --features rune/tooling
fi
cargo build --manifest-path desktop/Cargo.toml --locked --release --target-dir desktop/target "$@"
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
preview_id=com.epsilonrecords.chess.rune-preview
plutil -replace CFBundleIdentifier -string "$preview_id" "$app/Contents/Info.plist"
for key in CFBundleName CFBundleDisplayName; do
    plutil -replace "$key" -string "Epsilon Chess Rune" "$app/Contents/Info.plist"
done
codesign --force --sign - "$lib"
codesign --force --sign - --identifier "$preview_id" "$app"
codesign --verify --deep --strict "$app"
codesign --verify --deep --strict "$base"
ditto -c -k --keepParent "$app" build/EpsilonChessRune.zip

# Verify the delivered archive, including any independently signed helpers
# supplied by the release pipeline. Never re-sign the shipping bundle.
check="$(mktemp -d)"
trap 'rm -rf "$check"' EXIT
ditto -x -k build/EpsilonChessRune.zip "$check"
unpacked="$check/Epsilon Chess Rune.app"
test "$(plutil -extract CFBundleIdentifier raw "$base/Contents/Info.plist")" = com.epsilonrecords.chess
test "$(plutil -extract CFBundleIdentifier raw "$unpacked/Contents/Info.plist")" = "$preview_id"
codesign --verify --deep --strict "$unpacked"
codesign --verify --strict "$unpacked/Contents/Frameworks/libepsilon_desktop.dylib"
for helper in "$base"/Contents/MacOS/*; do
    [[ "$helper" == */EpsilonChess || ! -f "$helper" ]] && continue
    copy="$unpacked/Contents/MacOS/${helper##*/}"
    test -x "$copy"
    cmp "$helper" "$copy"
    codesign --verify --strict "$helper"
    codesign --verify --strict "$copy"
done
diff -qr "$base/Contents/Resources" "$unpacked/Contents/Resources"
