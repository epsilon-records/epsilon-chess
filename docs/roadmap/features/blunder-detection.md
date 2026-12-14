# Mistake and blunder detection

## Goal
Classify inaccuracies, mistakes, blunders and missed wins using configurable evaluation thresholds.

## Acceptance criteria
- Classification thresholds are documented and configurable;
- mate transitions are handled;
- unanalysed positions are not assigned false labels.

## Implementation notes
- Preserve the native SwiftUI macOS/iOS experience and Rust engine architecture.
- Add automated tests and user documentation.
- Verify chess-rule correctness and platform parity where applicable.
