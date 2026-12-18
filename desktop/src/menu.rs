use super::State;
use rune::{MenuItem, Shortcut};

/// Use the same actions as the side panel so confirmations and game rules
/// apply equally to menu clicks and key equivalents.
pub(super) fn items() -> Vec<MenuItem<State>> {
    [
        ("File", "Play as White", "White", "mod+n"),
        ("File", "Play as Black", "Black", "mod+shift+n"),
        ("File", "Local Two-Player Game", "Local", ""),
        ("File", "Computer vs Computer…", "Setup", ""),
        ("File", "Import PGN…", "Open PGN", "mod+o"),
        ("File", "Open FEN…", "Open FEN", ""),
        ("File", "Game Library…", "Library", ""),
        ("File", "Export PGN…", "Save PGN", ""),
        ("File", "Export FEN…", "Save FEN", ""),
        ("Game", "Settings…", "Settings", "mod+,"),
        ("Game", "Take Back Move", "Undo", "mod+alt+z"),
        ("Game", "Flip Board", "Flip", "mod+alt+f"),
        ("Game", "Offer Draw", "Draw", ""),
        ("Game", "Resign…", "Resign", "mod+alt+r"),
        ("Game", "Stop Match", "Stop", ""),
        ("Game", "Engine Tournament…", "Event", ""),
        ("Game", "Engine Gallery…", "Gallery", ""),
        ("Game", "Board Perspective…", "Board", ""),
        ("Analysis", "Hint", "Hint", "mod+shift+h"),
        ("Analysis", "Analyze Game…", "Coach", "mod+shift+a"),
        ("Analysis", "Opening Explorer…", "Explorer", ""),
        ("Analysis", "Repertoire…", "Repertoire", ""),
    ]
    .into_iter()
    .map(|(menu, title, action, keys)| {
        let item = MenuItem::with_action(title, move |s: &mut State, _| {
            if s.confirm.is_some() || !s.game.pending.is_empty() || !s.game.promotions.is_empty() {
                return;
            }
            if s.game.match_running {
                if !matches!(action, "Stop" | "Flip") {
                    return;
                }
            } else if action == "Stop" {
                return;
            }
            s.act(action);
        })
        .menu(menu)
        .id(action);
        if keys.is_empty() {
            item
        } else {
            item.key_equivalent(keys.parse::<Shortcut>().expect("valid Mac menu shortcut"))
        }
    })
    .collect()
}
