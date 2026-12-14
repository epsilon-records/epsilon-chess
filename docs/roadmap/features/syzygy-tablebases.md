# Syzygy endgame tablebases

## Goal
Integrate optional Syzygy tablebase probing for eligible endgame positions.

## Acceptance criteria
- Probe only supported piece counts and available tablebases;
- missing files fail gracefully;
- WDL/DTZ results are correctly surfaced.

## Implementation notes
- Preserve the native SwiftUI macOS/iOS experience and Rust engine architecture.
- Add automated tests and user documentation.
- Verify chess-rule correctness and platform parity where applicable.
