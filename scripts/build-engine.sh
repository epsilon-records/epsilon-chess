#!/usr/bin/env bash
# Build the universal macOS Rust engine XCFramework. Mobile targets are deferred.
set -euo pipefail
cd "$(dirname "$0")/.."

mac_targets=(aarch64-apple-darwin x86_64-apple-darwin)
rustup target add "${mac_targets[@]}" >/dev/null

for target in "${mac_targets[@]}"; do
  MACOSX_DEPLOYMENT_TARGET=14.0 cargo build --locked --manifest-path engine/Cargo.toml --release --lib --target "$target"
done

out=build/engine
rm -rf "$out" Frameworks/EpsilonEngine.xcframework
mkdir -p "$out" Frameworks

lipo -create -output "$out/libepsilon_engine_macos.a" \
  engine/target/aarch64-apple-darwin/release/libepsilon_engine.a \
  engine/target/x86_64-apple-darwin/release/libepsilon_engine.a

xcodebuild -create-xcframework \
  -library "$out/libepsilon_engine_macos.a" -headers engine/include \
  -output Frameworks/EpsilonEngine.xcframework >/dev/null

echo "Built universal macOS Frameworks/EpsilonEngine.xcframework"
