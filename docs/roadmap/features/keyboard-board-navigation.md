# Keyboard board navigation

## Behavior
- Clicking/tapping the board gives it keyboard focus.
- Arrow keys move a visible square cursor without wrapping across board edges.
- Return or Space activates the focused square through the normal legal-move selection path.
- Escape clears selection, pending move confirmation and promotion choice.
- Orientation-aware cursor movement follows the visible board when flipped.
- Existing legal-move validation, move confirmation and promotion selection remain authoritative.

## Validation
- [ ] Navigate all 64 squares in both board orientations.
- [ ] Select and play legal moves using only the keyboard.
- [ ] Illegal moves remain rejected.
- [ ] Promotion and confirm-move settings continue to work.
- [ ] Verify on macOS and iOS with a hardware keyboard.
