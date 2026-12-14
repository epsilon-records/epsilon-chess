# System appearance support

## Goal
Respect macOS and iOS system light/dark appearance with an explicit optional override.

## Acceptance criteria
- All screens remain legible in both appearances;
- controls use platform conventions;
- board theme preference remains independent.

## Implementation notes
- Preserve the native SwiftUI macOS/iOS experience and Rust chess engine architecture.
- Add automated tests and user documentation.
- Verify chess-rule correctness and platform parity where applicable.
