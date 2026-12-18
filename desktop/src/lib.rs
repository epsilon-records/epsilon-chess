//! Native Rune view for the macOS GameModel. No second rules implementation.
mod menu;
mod overlays;
use rune::{
    App, AppSpec, Color, Cx, El, Key, KeyEvent, Phase, PointerButton, Tx, col, el, row, text,
};
use serde::Deserialize;
use std::{
    ffi::{CStr, CString, c_char},
    sync::OnceLock,
    time::Duration,
};

type Dispatch = extern "C" fn(*const c_char) -> *const c_char;
static DISPATCH: OnceLock<Dispatch> = OnceLock::new();

#[derive(Default, Deserialize, PartialEq)]
struct Game {
    pieces: Vec<String>,
    white: bool,
    selected: i32,
    targets: Vec<usize>,
    last: Vec<usize>,
    queued: Vec<usize>,
    marks: Vec<usize>,
    origins: Vec<usize>,
    arrows: Vec<[usize; 2]>,
    promotions: Vec<String>,
    pending: String,
    caption: String,
    commentary: bool,
    voice_allowed: bool,
    voice_mode: String,
    position_context: String,
    captures: [Vec<String>; 2],
    legend: Vec<[String; 3]>,
    badge: String,
    explanation: String,
    status: String,
    notice: String,
    clocks: [String; 2],
    control: String,
    moves: String,
    match_running: bool,
    analyzing: bool,
    analysis: String,
}

#[derive(Default)]
struct State {
    game: Game,
    cursor: Option<usize>,
    confirm: Option<String>,
    tools: bool,
    preview: Option<overlays::Preview>,
}

impl State {
    fn allows_board_gesture(&self, index: usize, sq: usize) -> bool {
        self.confirm.is_none()
            && self.game.promotions.is_empty()
            && self.game.pending.is_empty()
            && square(index, self.game.white) == sq
    }

    fn send(&mut self, action: &str) -> bool {
        let input = CString::new(action).unwrap();
        let ptr = DISPATCH.get().unwrap()(input.as_ptr());
        assert!(!ptr.is_null());
        // The host keeps the UTF-8 snapshot alive until the next dispatch.
        let bytes = unsafe { CStr::from_ptr(ptr) }.to_bytes();
        let next: Game = serde_json::from_slice(bytes).expect("GameModel snapshot");
        assert_eq!(next.pieces.len(), 64);
        if next == self.game {
            return false;
        }
        if next.white != self.game.white || next.pieces != self.game.pieces {
            self.preview = None;
        }
        self.game = next;
        true
    }

    fn act(&mut self, action: &str) {
        if let Some(pending) = self.confirm.take() {
            if action == "Proceed" {
                self.send(&pending);
            }
            return;
        }
        if action == "Tools" || action == "Play" {
            self.tools = !self.tools;
            return;
        }
        if matches!(
            action,
            "Resign"
                | "White"
                | "Black"
                | "Local"
                | "Match"
                | "Open PGN"
                | "Open FEN"
                | "Paste PGN"
                | "Paste FEN"
        ) {
            self.confirm = Some(action.into());
        } else {
            self.send(action);
        }
    }
}

mod coordinates;
use coordinates::{name, square};

fn key(s: &mut State, e: &KeyEvent, _: &mut Tx) -> bool {
    let i = s.cursor.unwrap_or(52);
    match e.key {
        Key::Up => s.cursor = Some(if i >= 8 { i - 8 } else { i }),
        Key::Down => s.cursor = Some(if i < 56 { i + 8 } else { i }),
        Key::Left => s.cursor = Some(if i % 8 > 0 { i - 1 } else { i }),
        Key::Right => s.cursor = Some(if i % 8 < 7 { i + 1 } else { i }),
        Key::Text(ref t) if t == " " && s.cursor.is_some() => s.act(&name(square(i, s.game.white))),
        Key::Enter if s.cursor.is_some() => s.act(&name(square(i, s.game.white))),
        Key::Escape => {
            s.cursor = None;
            s.act("Cancel");
        }
        _ => return false,
    }
    true
}

fn color(v: u32) -> Color {
    let c = |n: u32| ((v >> n) & 255) as f32 / 255.;
    Color {
        r: c(16),
        g: c(8),
        b: c(0),
        a: 1.,
    }
}

fn piece(label: &str) -> &'static str {
    match label {
        "White king" => "♔",
        "White queen" => "♕",
        "White rook" => "♖",
        "White bishop" => "♗",
        "White knight" => "♘",
        "White pawn" => "♙",
        "Black king" => "♚",
        "Black queen" => "♛",
        "Black rook" => "♜",
        "Black bishop" => "♝",
        "Black knight" => "♞",
        "Black pawn" => "♟",
        _ => "",
    }
}

fn board(s: &State) -> El {
    let g = &s.game;
    let mut grid = col();
    for rank in 0..8 {
        let mut line = row();
        for file in 0..8 {
            let i = rank * 8 + file;
            let sq = square(i, g.white);
            let id = name(sq);
            let p = &g.pieces[sq];
            let legal = g.targets.contains(&sq);
            let fill = if g.selected == sq as i32 {
                0xf0b859
            } else if g.queued.contains(&sq) {
                0xe39090
            } else if legal {
                0x87d9aa
            } else if g.marks.contains(&sq) {
                0xcaa7f3
            } else if g.last.contains(&sq) {
                0xd4d57d
            } else if (rank + file) % 2 == 0 {
                0xe9e5d6
            } else {
                0x819f9c
            };
            let rated = g.last.last() == Some(&sq) && !g.badge.is_empty();
            let label = format!("{id} {p} {}", if legal { "legal target" } else { "" });
            let label = if rated {
                format!("{label} {}", g.explanation)
            } else {
                label
            };
            let mut tile = el()
                .key(id.clone())
                .role("button")
                .label(label)
                .size(72., 72.)
                .center()
                .fill(color(if s.cursor == Some(i) { 0x75baff } else { fill }))
                .on_secondary_press(move |s: &mut State, _, _| {
                    if s.allows_board_gesture(i, sq) {
                        s.act(&format!("mark {}", name(sq)));
                    }
                })
                .pointer_buttons([PointerButton::Secondary])
                .on_drag(move |s: &mut State, d, tx| {
                    let arrow = tx.button() == PointerButton::Secondary;
                    let blocked = !s.allows_board_gesture(i, sq);
                    match d.phase {
                        Phase::Down => s.preview = None,
                        Phase::Move if !blocked && (arrow || s.game.origins.contains(&sq)) => {
                            let [x, y] = overlays::center(i);
                            s.preview = Some(overlays::Preview {
                                from: sq,
                                point: [x + d.x - 36., y + d.y - 36.],
                                arrow,
                            });
                        }
                        Phase::Move => s.preview = None,
                        Phase::Up => {
                            s.preview = None;
                            if !d.cancelled()
                                && !blocked
                                && let Some(to) =
                                    coordinates::destination(i, d.x, d.y, s.game.white)
                            {
                                s.cursor = None;
                                let verb = if arrow { "arrow" } else { "drop" };
                                s.act(&format!("{verb} {}{}", name(sq), name(to)));
                            }
                        }
                    }
                })
                .on_press(move |s: &mut State| {
                    s.cursor = None;
                    s.act(&id)
                })
                .child(
                    text(if s.preview.is_some_and(|d| !d.arrow && d.from == sq) {
                        ""
                    } else {
                        piece(p)
                    })
                    .font(rune::TextStyle::new(46., 400.))
                    .color(color(0x10232b)),
                )
                .child(
                    text(name(sq))
                        .font(rune::TextStyle::new(11., 400.))
                        .color(color(0x233d40))
                        .absolute(3., 2.),
                );
            if rated {
                tile = tile.child(
                    el().size(24., 22.)
                        .absolute(47., 1.)
                        .radius(10.)
                        .fill(color(0x15212b))
                        .child(
                            text(g.badge.clone())
                                .font(rune::TextStyle::new(13., 600.))
                                .color(color(0xffffff)),
                        )
                        .center(),
                );
            }
            line = line.child(tile);
        }
        grid = grid.child(line);
    }
    overlays::draw(grid, s)
}

fn buttons(actions: &[&str]) -> El {
    let mut bar = row().gap(6.);
    for &a in actions {
        let action = a.to_owned();
        let title = match a {
            "First" => "⇤ First",
            "Back" => "← Back",
            "Next" => "Next →",
            "Live" => "Live ⇥",
            _ => a,
        };
        bar = bar.child(
            el().key(a.to_owned())
                .role("button")
                .label(a.to_owned())
                .focusable(true)
                .size(91., 32.)
                .radius(6.)
                .fill(color(0x32424e))
                .center()
                .on_press(move |s: &mut State| s.act(&action))
                .child(
                    text(title.to_owned())
                        .font(rune::TextStyle::new(16., 400.))
                        .color(color(0xffffff)),
                ),
        );
    }
    bar
}

fn note(value: &str) -> El {
    text(value.to_owned())
        .font(rune::TextStyle::new(17., 400.))
        .w_full()
        .wrap()
        .color(color(0xe1e9ed))
}

// Group equal victims so all five capturable kinds fit even after promotions.
// The host sends actual pieces in capture order, indexed by the capturing side.
fn captures(side: &str, taken: &[String]) -> El {
    let mut line = row().size(390., 54.).gap(3.);
    line = line.child(
        el().size(106., 54.).center().child(
            text(format!("{side} took"))
                .font(rune::TextStyle::new(17., 600.))
                .color(color(0xe1e9ed)),
        ),
    );
    for (i, label) in taken.iter().enumerate() {
        if taken[..i].contains(label) {
            continue;
        }
        let count = taken.iter().filter(|p| *p == label).count();
        let mut group = row()
            .size(53., 54.)
            .center()
            .label(format!("{side} captured {count} {label}"))
            .radius(5.)
            .fill(color(0xdce6e6))
            .child(
                text(piece(label))
                    .font(rune::TextStyle::new(42., 400.))
                    .color(color(0x10232b)),
            );
        if count > 1 {
            group = group.child(
                text(count.to_string())
                    .font(rune::TextStyle::new(16., 600.))
                    .color(color(0x10232b)),
            );
        }
        line = line.child(group);
    }
    line
}

fn legend(entries: &[[String; 3]]) -> El {
    let mut grid = col().key("move-legend").gap(3.);
    for chunk in entries.chunks(3) {
        let mut line = row().gap(3.);
        for [symbol, label, meaning] in chunk {
            line = line.child(
                el().size(128., 25.)
                    .center()
                    .radius(4.)
                    .fill(color(0x233541))
                    .label(format!("{symbol} {label}. {meaning}"))
                    .child(
                        text(format!("{symbol}  {label}"))
                            .font(rune::TextStyle::new(16., 500.))
                            .color(color(0xf3e7c7)),
                    ),
            );
        }
        grid = grid.child(line);
    }
    grid
}

fn view(s: &State, _: &mut Cx<State>) -> El {
    let g = &s.game;
    let mut navigation = vec!["First", "Back", "Next", "Live", "Flip"];
    if g.voice_allowed {
        navigation.push(if g.commentary { "Silence" } else { "Speak" });
    }
    let controls = if s.confirm.is_some() || !g.promotions.is_empty() || !g.pending.is_empty() {
        el().size(576., 32.)
    } else {
        buttons(&navigation)
    };
    let board_column = col()
        .size(576., 614.)
        .gap(6.)
        .child(controls)
        .child(board(s));
    // Eligible practice is always untimed. Keep the actual output mode
    // visible even while the user scrolls through a long recorded line.
    let header = if g.voice_allowed {
        format!("Untimed  ·  {}", g.voice_mode)
    } else {
        format!("White   {}          Black   {}", g.clocks[0], g.clocks[1])
    };
    let mut panel = col()
        .size(394., 614.)
        .gap(6.)
        .child(
            text(header)
                .key("game-header")
                .font(rune::TextStyle::new(20., 600.))
                .color(color(0xffffff)),
        )
        .child(note(&g.status));
    if let Some(action) = &s.confirm {
        panel = panel
            .child(note(&format!("{action} — change the current game?")))
            .child(buttons(&["Proceed", "Cancel"]));
    } else if !g.promotions.is_empty() {
        panel = panel
            .child(note("Promote to"))
            .child(buttons(
                &g.promotions.iter().map(String::as_str).collect::<Vec<_>>(),
            ))
            .child(buttons(&["Cancel"]));
    } else if !g.pending.is_empty() {
        panel = panel
            .child(note(&g.pending))
            .child(buttons(&["Confirm", "Cancel"]));
    } else if s.tools && !g.match_running {
        panel = panel
            .child(note("Files and saved games"))
            .child(buttons(&["Open PGN", "Save PGN", "Open FEN", "Save FEN"]))
            .child(buttons(&["PGN link", "FEN link"]))
            .child(buttons(&["Library", "Board", "Settings", "Play"]))
            .child(note("Match setup, tournaments and engines"))
            .child(buttons(&["Setup", "Event", "Gallery"]))
            .child(note("Analysis, openings and annotations"))
            .child(buttons(&["Coach", "Explorer", "Repertoire"]));
    } else if g.match_running {
        panel = panel.child(buttons(&["Stop", "Copy PGN"]));
    } else {
        panel = panel
            .child(note(&format!("New game   ·   {}", g.control)))
            .child(buttons(&["White", "Black", "Local", "Clock"]))
            .child(buttons(&["Match", "Undo", "Draw", "Resign"]))
            .child(buttons(&[
                "Tools",
                "Hint",
                if g.analyzing { "Halt" } else { "Analyze" },
                "Cancel",
            ]))
            .child(buttons(&["Paste PGN", "Copy PGN", "Paste FEN", "Copy FEN"]))
            .child(buttons(&["Board", "Library", "Settings"]));
    }
    if g.voice_allowed
        && s.tools
        && s.confirm.is_none()
        && g.promotions.is_empty()
        && g.pending.is_empty()
    {
        panel = panel.child(buttons(&["Captions"]));
    }
    if !s.tools || g.match_running {
        for (side, taken) in ["White", "Black"].into_iter().zip(&g.captures) {
            if !taken.is_empty() {
                panel = panel.child(captures(side, taken));
            }
        }
    }
    panel = panel.child(legend(&g.legend));
    let mut details = col().w_full().gap(6.);
    if let Some(i) = s.cursor {
        let sq = square(i, g.white);
        details = details.child(note(&format!(
            "{}  {}  ·  Enter selects",
            name(sq),
            g.pieces[sq]
        )));
    }
    for value in [&g.notice, &g.moves] {
        if !value.is_empty() {
            details = details.child(note(value));
        }
    }
    if !g.position_context.is_empty() {
        details = details.child(
            note(&format!(
                "Displayed position · {}\nStatic centipawns · + favors White",
                g.position_context
            ))
            .key("displayed-position"),
        );
    }
    for value in [&g.caption, &g.explanation, &g.analysis] {
        if !value.is_empty() {
            details = details.child(note(value));
        }
    }
    details = details.child(note("Arrows move  ·  Enter selects  ·  Esc cancels"));
    panel = panel.child(
        col()
            .key("feedback")
            .w_full()
            .grow(1.)
            .shrink()
            .min_h(0.)
            .scroll(rune::ScrollSpec::default())
            .child(details),
    );
    row()
        .w_full()
        .h_full()
        .center()
        .gap(22.)
        .fill(color(0x15212b))
        .child(board_column)
        .child(panel)
}

/// # Safety
/// Call once on the main thread with a callback returning a NUL-terminated
/// UTF-8 snapshot valid through the next call. The host owns both buffers.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn epsilon_run(dispatch: Dispatch) {
    DISPATCH.set(dispatch).unwrap();
    let size = (1024., 640.);
    let app = App::new(AppSpec {
        min_size: Some(size),
        on_key: Some(key),
        poll: Some(|s: &mut State, _, tx| {
            tx.wake_after(Duration::from_millis(150));
            s.send("")
        }),
        ..AppSpec::new(
            "Epsilon Chess · Rune",
            size,
            || {
                let mut s = State::default();
                s.send("");
                s
            },
            view,
        )
    });
    menu::items().into_iter().fold(app, App::menu_item).run();
}

#[cfg(test)]
mod tests {
    use super::*;
    use rune::{Env, Runtime};

    #[test]
    fn native_menu_shortcuts_parse() {
        let items = menu::items();
        assert_eq!(
            items
                .iter()
                .filter(|item| item.key_equivalent_shortcut().is_some())
                .count(),
            9
        );
    }

    #[test]
    fn secondary_press_waits_for_promotion_and_confirmation() {
        for white in [true, false] {
            let mut s = State::default();
            s.game.white = white;
            s.game.pieces = vec![String::new(); 64];
            let index = square(28, white);
            assert!(s.allows_board_gesture(index, 28));
            assert!(!s.allows_board_gesture(63 - index, 28));

            s.game.promotions.push("knight".into());
            let mut rt = Runtime::new(s, view, (1024., 640.), Env::new(true, 1.));
            rt.frame(0.);
            let (x, y) = rt.find("e4").unwrap();
            // The test runtime has no Swift dispatcher. A leaked mark would call it.
            assert!(!rt.state.allows_board_gesture(index, 28));
            rt.secondary_down(x, y);
            rt.secondary_up(x, y);
            rt.frame(1. / 60.);
            rt.state.game.promotions.clear();
            rt.state.game.pending = "a7a8n".into();
            assert!(!rt.state.allows_board_gesture(index, 28));
            rt.secondary_down(x, y);
            rt.secondary_up(x, y);
            rt.frame(1. / 60.);
            rt.state.game.pending.clear();
            assert!(rt.state.allows_board_gesture(index, 28));
            rt.state.confirm = Some("Local".into());
            assert!(!rt.state.allows_board_gesture(index, 28));
        }
    }

    #[test]
    fn drag_preview_tracks_pointer_and_cancel_restores_the_piece() {
        let mut s = State::default();
        s.game.white = true;
        s.game.pieces = vec![String::new(); 64];
        s.game.pieces[12] = "White pawn".into();
        s.game.origins.push(12);
        s.game.arrows.push([6, 21]);
        let mut rt = Runtime::new(s, view, (1024., 640.), Env::new(true, 1.));
        rt.frame(0.);
        let (x, y) = rt.find("e2").unwrap();
        let (ex, ey) = rt.find("e4").unwrap();
        rt.pointer_down(x, y);
        rt.pointer_move(ex, ey);
        rt.frame(1. / 60.);
        assert!(rt.find("annotations").is_some());
        let (px, py) = rt.find("drag-piece").unwrap();
        assert!((px - ex).abs() < 1. && (py - ey).abs() < 1.);
        rt.cancel_pointer();
        rt.frame(1. / 60.);
        assert!(rt.state.preview.is_none());
        assert!(rt.find("drag-piece").is_none());

        // The overlay must not intercept the next gesture on an empty square.
        rt.secondary_down(ex, ey);
        rt.pointer_move(x, y);
        rt.frame(1. / 60.);
        assert!(rt.state.preview.is_some_and(|p| p.arrow && p.from == 28));
        rt.cancel_pointer();
        rt.frame(1. / 60.);
        assert!(rt.state.preview.is_none());
    }

    #[test]
    fn both_orientations_have_all_squares_and_correct_hit_regions() {
        for white in [true, false] {
            let mut s = State::default();
            s.game.white = white;
            s.game.pieces = vec![String::new(); 64];
            let mut rt = Runtime::new(
                s,
                view,
                (1024., 640.),
                Env {
                    system_dark: true,
                    scale: 2.,
                },
            );
            rt.frame(0.);
            for i in 0..64 {
                let (x, y) = rt.find(&name(square(i, white))).unwrap();
                let (x0, y0) = rt.find(if white { "a8" } else { "h1" }).unwrap();
                assert!((x - x0 - (i % 8) as f32 * 72.).abs() < 1.);
                assert!((y - y0 - (i / 8) as f32 * 72.).abs() < 1.);
            }
            let (x, y) = rt.find("Local").unwrap();
            rt.pointer_down(x, y);
            rt.pointer_up(x, y);
            rt.frame(1. / 60.);
            assert_eq!(rt.state.confirm.as_deref(), Some("Local"));
        }
    }

    #[test]
    fn history_starts_at_board_edge_with_captures_and_voice() {
        let mut s = State::default();
        s.game.white = true;
        s.game.pieces = vec![String::new(); 64];
        s.game.voice_allowed = true;
        s.game.commentary = true;
        s.game.voice_mode = "Paid cloud voice".into();
        s.game.position_context = "White has the positional edge.".into();
        s.game.moves = "e4  e5  Nf3  Nc6  Nxe5  Nxe5".into();
        s.game.caption = "Move commentary ".repeat(20);
        s.game.captures = [vec!["Black pawn".into(); 8], vec!["White knight".into()]];
        s.game.legend = vec![["??".into(), "Blunder".into(), "Large loss".into()]; 9];
        s.game.analysis = "Recorded move evidence ".repeat(100);
        let mut rt = Runtime::new(s, view, (1024., 640.), Env::new(true, 1.));
        rt.frame(0.);
        let (first, top) = rt.find("First").unwrap();
        let (file, rank) = rt.find("a8").unwrap();
        assert!(((first - 45.5) - (file - 36.)).abs() < 1.);
        assert!(top < rank);
        assert!(rt.find("Silence").is_some());
        assert!(rt.find("move-legend").is_some());
        let (_, header) = rt.find("game-header").unwrap();
        let (_, legend) = rt.find("move-legend").unwrap();
        let (x, position) = rt.find("displayed-position").unwrap();
        assert!(0. < header && header < legend && legend < position && position < 640.);
        assert!(file + 7.5 * 72. < x && x < 1024.);
        assert!(rt.find("feedback").is_some());
    }
}
