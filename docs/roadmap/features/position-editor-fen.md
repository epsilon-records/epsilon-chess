# Position editor and FEN support

## Goal
Create and edit arbitrary chess positions, validate legality and load/save FEN.

## Acceptance criteria
- Piece placement, side to move, castling rights, en-passant square and move counters round-trip correctly;
- illegal positions are explained.

## Implementation notes
- Preserve the native SwiftUI macOS/iOS experience and Rust engine architecture.
- Add automated tests and user documentation.
- Verify chess-rule correctness and platform parity where applicable.
