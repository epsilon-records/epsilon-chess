# Online tournaments

## Goal
Support tournament creation/joining, pairings, standings and results.

## Acceptance criteria
- Pairings and standings are deterministic;
- time controls and eligibility are enforced;
- results are auditable;
- tournament state survives reconnects.

## Implementation notes
- Preserve the native SwiftUI macOS/iOS experience and Rust chess engine architecture.
- Add automated tests and user documentation.
- Verify chess-rule correctness and platform parity where applicable.
