# Casual-game takeback setting

## Behavior
- Takebacks are an explicit opt-in preference and are disabled by default.
- When enabled, the existing Undo action is available in untimed games.
- Timed games remain non-undoable so clock accounting cannot be manipulated.
- The preference persists in UserDefaults and is reset by Restore Defaults.
- Rated/competitive modes must not expose takebacks; those modes are not implemented yet.

## Validation
- [ ] Verify the default is off on a clean install.
- [ ] Verify the preference survives relaunch and Restore Defaults turns it off.
- [ ] Verify Undo is unavailable in timed games regardless of the preference.
- [ ] Verify Undo restores the previous legal position in untimed games.
