#!/usr/bin/env bash
# Build and smoke-test a standalone UCI engine for release distribution.
set -euo pipefail
cd "$(dirname "$0")/.."

platform="${1:-}"
mkdir -p dist

smoke_test() {
  local binary="$1"
  local output
  output="$( (
    printf 'uci\nisready\nposition startpos\ngo depth 2\n'
    sleep 3
    printf 'quit\n'
  ) | "$binary")"
  printf '%s\n' "$output"
  grep -q '^uciok$' <<<"$output"
  grep -q '^readyok$' <<<"$output"
  grep -q '^bestmove ' <<<"$output"
}

case "$platform" in
  macos)
    bash scripts/build-mac-uci.sh dist/epsilon-engine-macos-universal
    smoke_test dist/epsilon-engine-macos-universal
    shasum -a 256 dist/epsilon-engine-macos-universal >dist/epsilon-engine-macos-universal.sha256
    ;;
  linux)
    cargo build --locked --release --manifest-path engine/Cargo.toml --bin epsilon-engine
    cp engine/target/release/epsilon-engine dist/epsilon-engine-linux-x86_64
    chmod +x dist/epsilon-engine-linux-x86_64
    smoke_test dist/epsilon-engine-linux-x86_64
    sha256sum dist/epsilon-engine-linux-x86_64 >dist/epsilon-engine-linux-x86_64.sha256
    ;;
  *)
    echo "Usage: $0 macos|linux" >&2
    exit 2
    ;;
esac
