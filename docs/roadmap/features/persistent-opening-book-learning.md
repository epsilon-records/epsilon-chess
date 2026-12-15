# Persistent local opening-book learning

## Implemented behavior
- Optional setting learns from legal moves played in local games on this device.
- The book records positions from the first 20 full moves and counts move frequency.
- Position keys normalize away halfmove/fullmove counters while preserving piece placement, side to move, castling rights and en-passant state.
- The engine reuses the most frequently played legal move for an exact learned position.
- Book entries are validated against the current legal-move list before use.
- Users can disable learning and book use together, or reset all learned entries.
- Counts and position totals are shown in Settings.

## Privacy
- The learned book is stored in UserDefaults on the device.
- It is derived from locally played games; no game history or book data is uploaded.
- The built-in Epsilon opening book remains a separate preference.

## Validation
- Core tests cover frequency selection, legal-move filtering, move-counter normalization, opening-depth limits, persistence round-trip and reset.
- macOS and iOS CI validate app integration.
