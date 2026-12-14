# Engine-versus-engine matches

## Goal
Run local engine matches with configurable opponents, colors, time controls and match reports.

## Acceptance criteria
- Games alternate colors;
- match settings and PGNs are retained;
- engine processes are isolated and can be stopped safely.

## Implementation notes
- Preserve the native SwiftUI macOS/iOS experience and Rust chess engine architecture.
- Add automated tests and user documentation.
- Verify chess-rule correctness and platform parity where applicable.
