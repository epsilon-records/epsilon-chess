//! Native Rune view for the macOS GameModel. No second rules implementation.
use rune::{AppSpec, Color, Cx, El, Key, KeyEvent, Phase, Tx, col, el, row, text};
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
    promotions: Vec<String>,
    pending: String,
    caption: String,
    commentary: bool,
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
}

impl State {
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
                    if s.confirm.is_none() {
                        s.act(&format!("mark {}", name(sq)));
                    }
                })
                .on_drag(move |s: &mut State, d, _| {
                    if matches!(d.phase, Phase::Up)
                        && !d.cancelled()
                        && s.confirm.is_none()
                        && let Some(to) = coordinates::destination(i, d.x, d.y, s.game.white)
                    {
                        s.cursor = None;
                        s.act(&format!("drop {}{}", name(sq), name(to)));
                    }
                })
                .on_press(move |s: &mut State| {
                    s.cursor = None;
                    s.act(&id)
                })
                .child(
                    text(piece(p))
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
    grid
}

fn buttons(actions: &[&str]) -> El {
    let mut bar = row().gap(6.);
    for &a in actions {
        let action = a.to_owned();
        bar = bar.child(
            el().key(a.to_owned())
                .role("button")
                .label(a.to_owned())
                .focusable(true)
                .size(87., 32.)
                .radius(6.)
                .fill(color(0x32424e))
                .center()
                .on_press(move |s: &mut State| s.act(&action))
                .child(
                    text(a.to_owned())
                        .font(rune::TextStyle::new(14., 400.))
                        .color(color(0xffffff)),
                ),
        );
    }
    bar
}

fn view(s: &State, _: &mut Cx<State>) -> El {
    let g = &s.game;
    let note = |v: &str| {
        text(v.to_owned())
            .font(rune::TextStyle::new(15., 400.))
            .w_full()
            .wrap()
            .color(color(0xd0dce1))
    };
    let mut panel = col()
        .size(370., 576.)
        .gap(10.)
        .child(
            text("Epsilon Chess")
                .font(rune::TextStyle::new(25., 400.))
                .color(color(0xffffff)),
        )
        .child(note(&format!(
            "White   {}          Black   {}",
            g.clocks[0], g.clocks[1]
        )))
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
            .child(buttons(&["PGN link", "FEN link", "Captions"]))
            .child(buttons(&["Library", "Board", "Settings", "Play"]))
            .child(note("Match setup, tournaments and engines"))
            .child(buttons(&["Setup", "Event", "Gallery"]))
            .child(note("Analysis, openings and annotations"))
            .child(buttons(&["Coach", "Explorer", "Repertoire"]));
    } else if g.match_running {
        panel = panel.child(buttons(&["Stop", "Flip", "Copy PGN"]));
    } else {
        panel = panel
            .child(note(&format!("New game   ·   {}", g.control)))
            .child(buttons(&["White", "Black", "Local", "Clock"]))
            .child(buttons(&["Match", "Undo", "Draw", "Resign"]))
            .child(buttons(&[
                "Flip",
                "Hint",
                if g.analyzing { "Halt" } else { "Analyze" },
                "Cancel",
            ]))
            .child(buttons(&["Paste PGN", "Copy PGN", "Paste FEN", "Copy FEN"]))
            .child(buttons(&["First", "Back", "Next", "Live"]))
            .child(buttons(&["Tools", "Board", "Library", "Settings"]));
    }
    panel = panel
        .child(note(&g.notice))
        .child(note(&g.moves))
        .child(note(&if let Some(i) = s.cursor {
            let sq = square(i, g.white);
            format!("{}  {}  ·  Enter selects", name(sq), g.pieces[sq])
        } else {
            "Arrows move  ·  Enter selects  ·  Esc cancels".into()
        }))
        .child(note(
            &if g.commentary {
                format!("Captions · {}", g.caption)
            } else if !g.explanation.is_empty() {
                format!("{} · {}", g.explanation, g.analysis)
            } else {
                g.analysis.clone()
            }
            .chars()
            .take(150)
            .collect::<String>(),
        ));
    row()
        .w_full()
        .h_full()
        .center()
        .gap(28.)
        .fill(color(0x15212b))
        .child(board(s))
        .child(panel)
}

/// # Safety
/// Call once on the main thread with a callback returning a NUL-terminated
/// UTF-8 snapshot valid through the next call. The host owns both buffers.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn epsilon_run(dispatch: Dispatch) {
    DISPATCH.set(dispatch).unwrap();
    let size = (1024., 640.);
    rune::run(AppSpec {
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
}

#[cfg(test)]
mod tests {
    use super::*;
    use rune::{Env, Runtime};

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
}
