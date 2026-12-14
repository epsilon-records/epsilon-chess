# Engine time management

## Goal
Improve move-time allocation for fixed, increment and sudden-death controls.

## Acceptance criteria
- Engine respects UCI deadlines;
- avoids flagging in normal conditions;
- handles low remaining time and increments;
- timing tests are automated.

## Implementation notes
- Preserve the native SwiftUI macOS/iOS experience and Rust engine architecture.
- Add automated tests and user documentation.
- Verify chess-rule correctness and platform parity where applicable.
