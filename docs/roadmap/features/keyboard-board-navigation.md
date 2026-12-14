# Keyboard board navigation

## Goal
Support keyboard-based square selection, piece movement, move confirmation and board focus.

## Acceptance criteria
- All legal moves can be completed using keyboard only;
- focus is visible;
- shortcuts do not conflict with system commands;
- invalid moves are announced.

## Implementation notes
- Preserve the native SwiftUI macOS/iOS experience and Rust chess engine architecture.
- Add automated tests and user documentation.
- Verify chess-rule correctness and platform parity where applicable.
