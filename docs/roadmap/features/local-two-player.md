# Local two-player games

## Goal
Support human-vs-human games on one device, including side selection, clocks and optional takeback.

## Acceptance criteria
- Both sides can move;
- clocks and game-ending rules work;
- no engine moves are scheduled;
- the mode is clearly indicated.

## Implementation notes
- Keep the existing native SwiftUI macOS/iOS experience and Rust chess engine architecture.
- Preserve chess-rule correctness and platform parity where applicable.
- Add automated unit/integration tests and update user documentation.
- Do not claim completion until the feature is implemented and its acceptance criteria are verified.

## Status
This draft PR establishes the feature scope and acceptance criteria. Implementation and tests are the follow-up work for this feature PR.
