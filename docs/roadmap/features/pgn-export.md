# PGN export

## Goal
Export games as standards-compliant PGN, including headers, result, time control, starting position and optional comments/annotations.

## Acceptance criteria
- Exported files parse in independent chess software;
- SAN, promotions, castling, results and custom FEN starts are preserved;
- share/save uses native platform APIs.

## Implementation notes
- Keep the existing native SwiftUI macOS/iOS experience and Rust chess engine architecture.
- Preserve chess-rule correctness and platform parity where applicable.
- Add automated unit/integration tests and update user documentation.
- Do not claim completion until the feature is implemented and its acceptance criteria are verified.

## Status
This draft PR establishes the feature scope and acceptance criteria. Implementation and tests are the follow-up work for this feature PR.
