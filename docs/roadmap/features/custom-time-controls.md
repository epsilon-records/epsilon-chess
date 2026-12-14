# Custom time controls

## Goal
Allow users to define starting time and increment in addition to presets.

## Acceptance criteria
- Validate inputs and support common time-control formats;
- selected controls apply to both players and are recorded in game metadata.

## Implementation notes
- Keep the existing native SwiftUI macOS/iOS experience and Rust chess engine architecture.
- Preserve chess-rule correctness and platform parity where applicable.
- Add automated unit/integration tests and update user documentation.
- Do not claim completion until the feature is implemented and its acceptance criteria are verified.

## Status
This draft PR establishes the feature scope and acceptance criteria. Implementation and tests are the follow-up work for this feature PR.
