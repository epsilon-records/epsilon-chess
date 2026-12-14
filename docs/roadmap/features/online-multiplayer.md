# Online multiplayer

## Goal
Implement secure online games with matchmaking, reconnection and authoritative server-side move validation.

## Acceptance criteria
- Moves are validated server-side;
- reconnect restores the exact game;
- clocks are authoritative;
- transport failures are handled cleanly.

## Implementation notes
- Preserve the native SwiftUI macOS/iOS experience and Rust chess engine architecture.
- Add automated tests and user documentation.
- Verify chess-rule correctness and platform parity where applicable.
