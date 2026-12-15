# Position editor and FEN support

## Implemented behavior
- Load an editable six-field FEN string into a new game position.
- Export the current position as FEN using the native share sheet.
- Validate positions through the Rust chess engine; invalid FEN is rejected before the active game is changed.
- Preserve side to move, castling rights, en-passant target, halfmove clock and fullmove number.
- A loaded position starts a fresh game history and uses the configured time control.

## Automated validation
- Core tests verify six-field FEN round-trip, side to move and move counters.
- Core tests verify malformed and kingless positions are rejected.
- macOS and iOS CI validate that the app targets compile.

## Remaining manual verification
- Exercise load/export flows on physical macOS and iOS devices and confirm native share-sheet behavior.
