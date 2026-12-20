#!/usr/bin/env bash
# Exact keys only. No fallback from PRs to shared or trusted product caches.
set -euo pipefail
test "$GITHUB_EVENT_NAME" = pull_request
fingerprint() { shasum -a 256 | cut -d' ' -f1; }
tools=$(
  {
    rustc -vV
    cargo -V
    uname -sm
    printf '%s\n' "${RUSTFLAGS:-}" "${CARGO_ENCODED_RUSTFLAGS:-}" "${SWIFTFLAGS:-}" "${ImageVersion:-}"
    git rev-parse HEAD:.github HEAD:scripts HEAD:engine/Cargo.toml HEAD:engine/Cargo.lock
    if [[ "$RUNNER_OS" == macOS ]]; then
      xcodebuild -version
      xcrun --show-sdk-version
      swift --version
      echo 'macOS 14.0 arm64+x86_64, Swift debug, release -enable-testing, production'
    fi
  } | fingerprint
)
echo "tools=$tools"
echo "engine=$(git rev-parse HEAD:engine)"
# Tracked inputs only. Include optional Package.resolved and workspace config.
echo "swift=$(git ls-tree -r HEAD -- Sources Tests Resources Package.swift Package.resolved .swiftpm | fingerprint)"
