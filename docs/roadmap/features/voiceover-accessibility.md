# VoiceOver and accessibility

## Behavior
- The 2D board exposes a labelled, contained set of 64 square controls.
- Square labels include coordinates and piece identity; values announce selection, legal destinations and check.
- Default accessibility actions route through the same legal-move selection path as touch/mouse.
- The 3D board provides an equivalent accessible 8×8 virtual grid while preserving SceneKit gestures for sighted users.
- The game status is exposed as a frequently updated value.

## Validation
- [ ] VoiceOver can traverse all 64 squares in 2D and 3D.
- [ ] Square labels include coordinate, piece or empty state.
- [ ] Selection and legal moves can be completed using VoiceOver without relying on color.
- [ ] Game status changes are announced.
- [ ] Verify on macOS and iOS.
