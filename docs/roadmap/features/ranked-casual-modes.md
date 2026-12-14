# Ranked and casual games

## Goal
Separate rated matchmaking from casual play and enforce mode-specific rules.

## Acceptance criteria
- Rules and rating consequences are explicit before a game;
- takebacks/hints are controlled in rated play;
- disconnect and timeout outcomes are defined.

## Implementation notes
- Preserve the native SwiftUI macOS/iOS experience and Rust chess engine architecture.
- Add automated tests and user documentation.
- Verify chess-rule correctness and platform parity where applicable.
