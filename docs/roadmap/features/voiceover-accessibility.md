# VoiceOver and accessibility

## Goal
Provide accessible square/piece labels, move announcements, game status and settings controls on macOS and iOS.

## Acceptance criteria
- VoiceOver can identify every square and piece;
- selection and move actions are possible without relying on color;
- accessibility audit covers core flows.

## Implementation notes
- Preserve the native SwiftUI macOS/iOS experience and Rust chess engine architecture.
- Add automated tests and user documentation.
- Verify chess-rule correctness and platform parity where applicable.
