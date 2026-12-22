#!/bin/sh
set -eu
cd "$(dirname "$0")"
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$HOME/.cache/agent/epsilon-board}"
cargo build --locked --release --target wasm32-unknown-unknown --lib
cp "$CARGO_TARGET_DIR/wasm32-unknown-unknown/release/epsilon_board.wasm" web/
if [ "${1:-}" = test ]; then
  cargo build --locked --release --example frame
  node parity.mjs "$CARGO_TARGET_DIR/release/examples/frame"
fi
