# Custom time controls

## Goal
Allow users to define starting time and increment in addition to presets.

## Implemented behavior
- Native settings support preset and custom time controls on macOS and iOS.
- Custom starting time is validated to 0.1–180 minutes; increment is validated to 0–180 seconds.
- Invalid, non-finite, and out-of-range values cannot replace the selected control.
- The selected control applies to both players in new games.
- The active game's starting time and increment are persisted with its resumable game snapshot.
- Time-control labels and Bullet/Blitz/Rapid/Classical categories are covered by unit tests.

## Validation
- Core validation tests cover inclusive boundaries, invalid ranges, NaN and infinity.
- CI must pass on macOS and iOS before this feature is considered complete.

## Status
Implemented. The active-game snapshot stores the control and both remaining clocks so an interrupted timed game can resume with its time control intact.
