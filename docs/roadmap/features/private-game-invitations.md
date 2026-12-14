# Private games and invitations

## Goal
Allow users to invite another player to a private game with a shareable invitation.

## Acceptance criteria
- Invitations are unguessable and revocable;
- expiry and access control are enforced;
- guests can join supported clients.

## Implementation notes
- Preserve the native SwiftUI macOS/iOS experience and Rust chess engine architecture.
- Add automated tests and user documentation.
- Verify chess-rule correctness and platform parity where applicable.
