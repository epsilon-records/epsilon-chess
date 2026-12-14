#!/usr/bin/env bash
# Build the Rust engine for macOS, iOS devices, and iOS simulators, then assemble
# one XCFramework consumed by both Apple app targets.
set -euo pipefail
cd "$(dirname "$0")/.."

mac_targets=(aarch64-apple-darwin x86_64-apple-darwin)
ios_targets=(aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios)
rustup target add "${mac_targets[@]}" "${ios_targets[@]}" >/dev/null

for target in "${mac_targets[@]}"; do
  MACOSX_DEPLOYMENT_TARGET=14.0 cargo build --manifest-path engine/Cargo.toml --release --lib --target "$target"
done

export IPHONEOS_DEPLOYMENT_TARGET=17.0
for target in aarch64-apple-ios; do
  SDKROOT="$(xcrun --sdk iphoneos --show-sdk-path)" cargo build --manifest-path engine/Cargo.toml --release --lib --target "$target"
done
for target in aarch64-apple-ios-sim x86_64-apple-ios; do
  SDKROOT="$(xcrun --sdk iphonesimulator --show-sdk-path)" cargo build --manifest-path engine/Cargo.toml --release --lib --target "$target"
done

out=build/engine
rm -rf "$out" Frameworks/EpsilonEngine.xcframework
mkdir -p "$out" Frameworks

lipo -create -output "$out/libepsilon_engine_macos.a" \
  engine/target/aarch64-apple-darwin/release/libepsilon_engine.a \
  engine/target/x86_64-apple-darwin/release/libepsilon_engine.a
lipo -create -output "$out/libepsilon_engine_simulator.a" \
  engine/target/aarch64-apple-ios-sim/release/libepsilon_engine.a \
  engine/target/x86_64-apple-ios/release/libepsilon_engine.a

xcodebuild -create-xcframework \
  -library "$out/libepsilon_engine_macos.a" -headers engine/include \
  -library engine/target/aarch64-apple-ios/release/libepsilon_engine.a -headers engine/include \
  -library "$out/libepsilon_engine_simulator.a" -headers engine/include \
  -output Frameworks/EpsilonEngine.xcframework >/dev/null

echo "Built macOS + iOS device + iOS simulator Frameworks/EpsilonEngine.xcframework"
