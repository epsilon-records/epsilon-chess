# Game sharing

## Goal
Share games and positions using PGN, FEN and a read-only replay link.

## Acceptance criteria
- Shared content opens on supported platforms;
- private games require permission;
- links do not expose unrelated account data.

## Implementation notes
- Preserve the native SwiftUI macOS/iOS experience and Rust chess engine architecture.
- Add automated tests and user documentation.
- Verify chess-rule correctness and platform parity where applicable.
