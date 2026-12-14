# Cloud synchronization

## Goal
Synchronize game history, settings and repertoires across Mac, iPhone and iPad.

## Acceptance criteria
- Conflict handling is explicit;
- sync is encrypted in transit;
- offline edits reconcile safely;
- users can disable sync and export their data.

## Implementation notes
- Preserve the native SwiftUI macOS/iOS experience and Rust chess engine architecture.
- Add automated tests and user documentation.
- Verify privacy, security and offline behavior before enabling sync by default.
