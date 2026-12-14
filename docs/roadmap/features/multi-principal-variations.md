# Multiple principal variations

## Goal
Display configurable top engine lines with independent evaluation, depth and continuation.

## Acceptance criteria
- Engine protocol supports multiple lines;
- UI identifies each line and updates safely;
- unsupported engine settings degrade gracefully.

## Implementation notes
- Preserve the native SwiftUI macOS/iOS experience and Rust engine architecture.
- Add automated tests and user documentation.
- Verify chess-rule correctness and platform parity where applicable.
