# Board annotations

## Implemented
- Toggle square highlights from the board in Classic 2D and 3D.
- Draw and remove arrows in both board perspectives.
- Add, edit and clear a text note for a position.
- Undo arrows and highlights per position within the current game, and clear arrows, highlights or both without losing the note.
- Persist annotations locally by the exact starting FEN and UCI move prefix.
- Load the correct annotations while reviewing earlier positions.
- Export notes and arrows as PGN comments and standard `[%csl]` / `[%cal]` directives at the matching ply.
- Annotations remain local; they are not uploaded or synchronized.

## Validation
- PGN export tests cover comments before the first move and after a selected ply.
- macOS and iOS CI validate the app and engine bridge.

## Limits
- Square highlights use the current single purple style; configurable colors and shapes are not included.
- Notes are position-level rather than separate per-move annotation records.
- Annotation-specific import UI is not provided.
