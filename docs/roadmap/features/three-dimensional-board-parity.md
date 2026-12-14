# 3D board feature parity

## Goal
Bring legal-move indicators, selected-square and last-move highlights, arrows, hints and annotations to both 3D perspectives.

## Acceptance criteria
- All board overlays match 2D semantics;
- taps and drags select the intended squares;
- rendering remains responsive during engine updates.

## Implementation notes
- Preserve the native SwiftUI macOS/iOS experience and Rust chess engine architecture.
- Add automated tests and user documentation.
- Verify chess-rule correctness and platform parity where applicable.
