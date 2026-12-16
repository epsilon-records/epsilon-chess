# Analysis board and saved variations

## Implemented behavior
- Explore legal continuations from the current or reviewed position without mutating the active game.
- Step backward within the current variation and reset to its branch point.
- Save named variations locally, rename them, reload them, and delete them.
- Associate newly explored lines with the loaded variation as child branches; display saved branches with hierarchy indentation.
- Delete a variation and its descendants together to avoid orphaned branches.
- Export nested PGN RAV branches through the recursive core PGN exporter.
- Store the original game start FEN, main-line prefix and variation continuation so branches can be reconstructed.
- Promote a selected saved variation into the main line only after an explicit user action.
- When a timed game is promoted, both clocks restart from the configured starting time.

## Validation
- Core tests verify that branching a game at a historical ply leaves the original record unchanged.
- macOS and iOS CI validate the SwiftUI integration.

## Remaining
- Add end-to-end UI coverage for creating, reloading, deleting, and exporting a multi-level variation tree.
