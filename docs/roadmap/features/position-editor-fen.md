# Position editor and FEN support

## Behavior
- Load an editable six-field FEN string into a new game position.
- Export the current position as FEN using the native share sheet.
- Validate the position through the Rust chess engine; reject invalid FEN without changing the current game.
- Preserve side to move, castling rights, en-passant target, halfmove clock and fullmove number.
- A loaded position starts a fresh game history and uses the configured time control.

## Validation
- [ ] FEN round-trip covers side, castling, en-passant and move counters.
- [ ] Invalid FEN leaves the current game unchanged and displays an actionable error.
- [ ] Load and export work on macOS and iOS.
