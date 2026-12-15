# Persistent game library

## Implemented behavior
- Active games are saved after every move, including untimed games.
- Timed games also persist clock values during play.
- Version 2 snapshots preserve custom starting FEN, time control, both clocks, player color and local two-player mode.
- Version 1 active-game snapshots remain readable and migrate on the next save.
- Completed games are archived locally with PGN, result, date and time-control metadata.
- The library supports newest-first sorting, search, review/reopen, PGN sharing and deletion.
- The archive is capped at 200 completed games.
- Encoding and archived-PGN reopen errors are surfaced in the game-library UI.

## Privacy and storage
- Game snapshots and the archive remain in local app preferences; no game data is uploaded.
- UserDefaults does not expose a synchronous write-failure result, so low-level disk-full durability cannot be guaranteed by this implementation.

## Validation
- macOS and iOS CI validate compilation and core engine tests.
- Manual relaunch, timed-clock recovery, local two-player recovery and library interaction should be checked on installed macOS/iOS builds before release.
