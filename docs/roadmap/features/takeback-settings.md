# Undo and redo of moves

## Behavior
- Undo (⌘Z) and Redo (⇧⌘Z) are on by default in casual games against the computer and in two-player games, timed or untimed.
- Against the computer, one Undo returns to the player's own turn. It removes the computer's reply and the player's move. If the computer is still thinking, its search stops and only the player's move is removed.
- In a two-player game, one Undo removes one move.
- In a timed game, Undo sets both clocks to their values at the start of the turn it returns to. Redo restores the clocks as they were when Undo was chosen. The clocks keep this history after a relaunch. Games saved by older versions use their saved clocks.
- A resignation, agreed draw or draw claim is undone alone, and the moves stay. After a flag fall, Undo goes back to the turn before it, because the final position has no time left. In casual games against the computer, if your clock expires, **Undo & Reset Clock** also resets your clock to the game’s starting time. The computer keeps its restored time. For example, a 10-minute game gives you 10 minutes, regardless of earlier increments.
- Redo lasts until a new move or result, or until the app closes.
- Undo is unavailable while reviewing an earlier move and during engine matches.
- **Allow takebacks** in Settings → Game turns both off. A choice stored by an earlier version is kept. Restore Defaults turns them on.
- Rated, competitive and online games must never offer Undo or Redo. They must create their game as competitive, which blocks both in the game model.

## What ⌘Z affects
1. While text is being edited, ⌘Z and ⇧⌘Z undo and redo the text.
2. Otherwise they undo and redo moves.
3. They never change arrows, highlights or position notes. Those have their own undo, the U key on the focused board (PR #222). Marks belong to a position, so they leave and return with it.

## Validation
`TakebackTests` covers the default, both colors, the clocks, cancelled searches, flag falls, relaunch, competitive games and text editing. Check in the running app:
- [ ] ⌘Z in a Settings text field, the FEN field and a position note changes only the text.
- [ ] ⌘Z and the toolbar button take back a move while the computer is thinking.
- [ ] VoiceOver reads Undo Move and Redo Move with their state.
