# Responsive layouts

## Goal
Adapt board, move list and analysis panels to window sizes and iPhone/iPad orientations.

## Acceptance criteria
- No clipping at supported sizes;
- panels adapt predictably;
- minimum macOS window size is reasonable;
- iPhone safe areas are respected.

## Implementation notes
- Preserve the native SwiftUI macOS/iOS experience and Rust chess engine architecture.
- Add automated tests and user documentation.
- Verify chess-rule correctness and platform parity where applicable.
