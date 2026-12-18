#!/usr/bin/env bash
# Build the host-architecture library for SwiftPM and the standard Mac bundle.
set -euo pipefail
cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=14.0
set --
# Only the disposable gameplay test package accepts Rune automation.
if [[ "${GITHUB_ACTIONS:-}" == true && "${RUNE_TEST_TOOLING:-}" == 1 ]]; then
    set -- --features rune/tooling
fi
cargo build --manifest-path desktop/Cargo.toml --locked --release --target-dir desktop/target "$@"
