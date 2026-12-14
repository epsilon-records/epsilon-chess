# Move navigation and replay

## Goal
Add first/previous/next/last navigation and clickable move-list navigation with board-position synchronization.

## Acceptance criteria
- Every navigation action restores the exact position, clocks and move metadata;
- keyboard shortcuts work;
- navigation never changes the saved game.

## Implementation notes
- Keep the existing native SwiftUI macOS/iOS experience and Rust chess engine architecture.
- Preserve chess-rule correctness and platform parity where applicable.
- Add automated unit/integration tests and update user documentation.
- Do not claim completion until the feature is implemented and its acceptance criteria are verified.

## Status
This draft PR establishes the feature scope and acceptance criteria. Implementation and tests are the follow-up work for this feature PR.
