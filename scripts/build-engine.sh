#!/usr/bin/env bash
# Builds the Rust engine (engine/) as a universal static library and wraps it, with its C
# header and module map, in Frameworks/EpsilonEngine.xcframework for the Swift package.
# Run it before `swift build` / `swift test` and after any change under engine/.
set -euo pipefail
cd "$(dirname "$0")/.."

targets=(aarch64-apple-darwin x86_64-apple-darwin)
rustup target add "${targets[@]}" >/dev/null
for t in "${targets[@]}"; do
  MACOSX_DEPLOYMENT_TARGET=14.0 cargo build --manifest-path engine/Cargo.toml --release --lib --target "$t"
done

out=build/engine
rm -rf "$out" Frameworks/EpsilonEngine.xcframework
mkdir -p "$out" Frameworks
lipo -create -output "$out/libepsilon_engine.a" \
  engine/target/aarch64-apple-darwin/release/libepsilon_engine.a \
  engine/target/x86_64-apple-darwin/release/libepsilon_engine.a

xcodebuild -create-xcframework \
  -library "$out/libepsilon_engine.a" -headers engine/include \
  -output Frameworks/EpsilonEngine.xcframework >/dev/null
echo "Built Frameworks/EpsilonEngine.xcframework"
