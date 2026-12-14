# Persistent game library

## Goal
Automatically save completed and in-progress games locally; restore the active game after relaunch; provide search, sorting, deletion and safe migration.

## Acceptance criteria
- Game state survives app relaunch;
- interrupted games resume accurately;
- games can be browsed and deleted;
- storage failures are surfaced without data loss.

## Implementation notes
- Keep the existing native SwiftUI macOS/iOS experience and Rust chess engine architecture.
- Preserve chess-rule correctness and platform parity where applicable.
- Add automated unit/integration tests and update user documentation.
- Do not claim completion until the feature is implemented and its acceptance criteria are verified.

## Status
This draft PR establishes the feature scope and acceptance criteria. Implementation and tests are the follow-up work for this feature PR.
