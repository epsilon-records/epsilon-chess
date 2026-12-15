# PGN export

## Implemented behavior
- Export games through the native SwiftUI share/save interface.
- Export SAN movetext and the final result with escaped standard tag pairs.
- Include `SetUp` and `FEN` tags when a game starts from a custom position.
- Include the standard `TimeControl` header in seconds plus increment; untimed games use `-`.
- Preserve custom-position metadata so another PGN reader can reconstruct the initial position.

## Automated validation
- Tests cover escaped headers, result tags, custom-FEN setup tags, import round-trip and time-control conversion.
- macOS and iOS CI validate the app integration.

## Remaining
- Optional user comments and board annotations are not included in exported PGN yet.
- Independent third-party reader validation remains a release checklist item.
