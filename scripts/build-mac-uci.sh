#!/usr/bin/env bash
# Shared by the standalone release and the nested app helper.
set -euo pipefail
cd "$(dirname "$0")/.."
output="${1:?output path required}"
rustup target add aarch64-apple-darwin x86_64-apple-darwin
for target in aarch64-apple-darwin x86_64-apple-darwin; do
  cargo build --locked --release --manifest-path engine/Cargo.toml --bin epsilon-engine --target "$target"
done
lipo -create \
  engine/target/aarch64-apple-darwin/release/epsilon-engine \
  engine/target/x86_64-apple-darwin/release/epsilon-engine \
  -output "$output"
chmod +x "$output"
