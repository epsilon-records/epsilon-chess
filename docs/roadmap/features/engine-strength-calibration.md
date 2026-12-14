# Engine evaluation and search calibration

## Goal
Improve evaluation/search calibration with reproducible benchmark suites and regression gates.

## Acceptance criteria
- Benchmarks are reproducible;
- strength claims include sample size and uncertainty;
- changes do not silently regress correctness or UCI compliance.

## Implementation notes
- Preserve the native SwiftUI macOS/iOS experience and Rust engine architecture.
- Add automated tests and user documentation.
- Verify chess-rule correctness and platform parity where applicable.
