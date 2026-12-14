# PGN import

## Goal
Import one or many PGN games with validation, error reporting and replay support.

## Acceptance criteria
- Valid PGNs import with tags and variations preserved where supported;
- malformed games report actionable errors;
- large files do not block the UI.

## Implementation notes
- Keep the existing native SwiftUI macOS/iOS experience and Rust chess engine architecture.
- Preserve chess-rule correctness and platform parity where applicable.
- Add automated unit/integration tests and update user documentation.
- Do not claim completion until the feature is implemented and its acceptance criteria are verified.

## Status
This draft PR establishes the feature scope and acceptance criteria. Implementation and tests are the follow-up work for this feature PR.
