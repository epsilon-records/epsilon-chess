//! C interface for the macOS app. Strings in and out are UTF-8; every string the library
//! returns must be released with `ec_string_free`. Complex results are JSON.

use std::ffi::{c_char, CStr, CString};
use std::time::Duration;

use crate::board::{Board, START_FEN};
use crate::game::Game;
use crate::procedure::{Decision, PlayingStyle, ProcedureEngine, ProcedureLimits};
use crate::rules::PIECE_NAMES;
use crate::types::*;

fn json_string(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 2);
    out.push('"');
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

fn give(s: String) -> *mut c_char {
    CString::new(s)
        .map(CString::into_raw)
        .unwrap_or(std::ptr::null_mut())
}

unsafe fn read(s: *const c_char) -> Option<String> {
    if s.is_null() {
        return None;
    }
    CStr::from_ptr(s).to_str().ok().map(str::to_owned)
}

fn color_key(c: usize) -> &'static str {
    if c == WHITE {
        "white"
    } else {
        "black"
    }
}

fn move_json(b: &mut Board, m: Move) -> String {
    format!(
        "{{\"uci\":{},\"san\":{},\"from\":{},\"to\":{},\"promotion\":{},\"castle\":{},\"enPassant\":{}}}",
        json_string(&m.uci()),
        json_string(&b.san(m)),
        m.from(),
        m.to(),
        m.promotion().map(|k| json_string(PIECE_NAMES[k])).unwrap_or_else(|| "null".into()),
        m.is_castle(),
        m.is_en_passant()
    )
}

pub fn state_json(g: &Game) -> String {
    let mut b = g.current().clone();
    let board: Vec<String> = (0..64)
        .map(|s| match b.piece_at(s) {
            Some((c, k)) => format!(
                "{{\"color\":\"{}\",\"kind\":\"{}\"}}",
                color_key(c),
                PIECE_NAMES[k]
            ),
            None => "null".into(),
        })
        .collect();
    let result = g.result();
    let moves = if result.is_some() {
        vec![]
    } else {
        b.legal_moves()
    };
    let claims = if result.is_none() {
        g.draw_claims(&moves)
            .into_iter()
            .map(|(mv, reason)| {
                let uci = mv.map_or_else(|| "null".into(), |m| json_string(&m.uci()));
                format!(
                    r#"{{"uci":{},"reason":{}}}"#,
                    uci,
                    json_string(&reason.description())
                )
            })
            .collect::<Vec<_>>()
            .join(",")
    } else {
        String::new()
    };
    let legal: Vec<String> = moves
        .into_iter()
        .map(|m| move_json(&mut b.clone(), m))
        .collect();
    let history: Vec<String> = g
        .moves
        .iter()
        .zip(&g.sans)
        .map(|(m, san)| {
            format!(
                "{{\"uci\":{},\"san\":{},\"from\":{},\"to\":{}}}",
                json_string(&m.uci()),
                json_string(san),
                m.from(),
                m.to()
            )
        })
        .collect();
    let result_json = match result {
        Some(r) => format!(
            "{{\"kind\":\"{}\",\"winner\":{},\"text\":{}}}",
            r.key(),
            r.winner()
                .map(|w| format!("\"{}\"", color_key(w)))
                .unwrap_or_else(|| "null".into()),
            json_string(&r.description())
        ),
        None => "null".into(),
    };
    let reading = result.is_none().then(|| crate::eval::explanation::read(&b));
    let facts = reading.as_ref().map(|r| {
        let optional = |value: &Option<String>| value.as_deref().map(json_string).unwrap_or_else(|| "null".into());
        format!(r#"{{"position":{},"material":{},"whiteStrength":{},"blackStrength":{},"whiteTarget":{},"blackTarget":{},"whiteMinorPlan":{},"blackMinorPlan":{}}}"#,
            r.position, r.material, optional(&r.strengths[0]), optional(&r.strengths[1]),
            optional(&r.targets[0]), optional(&r.targets[1]),
            optional(&r.minor_plans[0]), optional(&r.minor_plans[1]))
    });
    let in_check = b.in_check();
    let opening = match g.opening() {
        Some((eco, name)) => format!(
            "{{\"eco\":{},\"name\":{}}}",
            json_string(eco),
            json_string(name)
        ),
        None => "null".into(),
    };
    format!(
        "{{\"fen\":{},\"side\":\"{}\",\"inCheck\":{},\"fullmove\":{},\"halfmove\":{},\"board\":[{}],\"legal\":[{}],\"drawClaims\":[{}],\"history\":[{}],\"result\":{},\"adjudicated\":{},\"position\":{},\"positionExplanation\":{},\"reading\":{},\"opening\":{}}}",
        json_string(&b.to_fen()),
        color_key(b.side),
        in_check,
        b.fullmove,
        b.halfmove,
        board.join(","),
        legal.join(","),
        claims,
        history.join(","),
        result_json,
        g.adjudication.is_some(),
        json_string(&g.position_command()),
        reading.map(|r| json_string(&r.summary())).unwrap_or_else(|| "null".into()),
        facts.unwrap_or_else(|| "null".into()),
        opening
    )
}

pub fn decision_json(d: &Decision) -> String {
    let notes: Vec<String> = d
        .notes
        .iter()
        .map(|n| {
            format!(
                "{{\"step\":{},\"title\":{},\"text\":{},\"decisive\":{}}}",
                n.step as u8,
                json_string(n.step.title()),
                json_string(&n.text),
                n.decisive
            )
        })
        .collect();
    format!(
        "{{\"uci\":{},\"san\":{},\"from\":{},\"to\":{},\"source\":\"{}\",\"label\":{},\"step\":{},\"summary\":{},\"notes\":[{}],\"line\":{},\"evaluation\":{}}}",
        json_string(&d.mv.uci()),
        json_string(&d.san),
        d.mv.from(),
        d.mv.to(),
        d.source.key(),
        json_string(d.source.label()),
        d.source.step().map(|s| (s as u8).to_string()).unwrap_or_else(|| "null".into()),
        json_string(&d.summary),
        notes.join(","),
        json_string(&d.line),
        d.evaluation.as_deref().map(json_string).unwrap_or_else(|| "null".into())
    )
}

fn limits(max_depth: u32, time_ms: u32, mate_moves: u32, use_book: bool) -> ProcedureLimits {
    limits_with_style(max_depth, time_ms, mate_moves, use_book, 0)
}
fn limits_with_style(
    max_depth: u32,
    time_ms: u32,
    mate_moves: u32,
    use_book: bool,
    style: u32,
) -> ProcedureLimits {
    ProcedureLimits {
        use_book,
        max_depth: max_depth.max(1),
        time: (time_ms > 0).then(|| Duration::from_millis(time_ms as u64)),
        node_limit: None,
        mate_moves,
        style: PlayingStyle::from_code(style),
    }
}

/// A new game from a FEN, or the standard start when `fen` is null or empty. Null if the FEN is invalid.
///
/// # Safety
/// `fen` must be null or point to a valid NUL-terminated UTF-8 C string. Free the returned pointer with `ec_game_free`.
#[no_mangle]
pub unsafe extern "C" fn ec_game_new(fen: *const c_char) -> *mut Game {
    let fen = read(fen)
        .filter(|s| !s.trim().is_empty())
        .unwrap_or_else(|| START_FEN.to_string());
    match Game::new(&fen) {
        Some(g) => Box::into_raw(Box::new(g)),
        None => std::ptr::null_mut(),
    }
}

///
/// # Safety
/// `game` must be null or a live pointer returned by `ec_game_new` that has not already been freed.
#[no_mangle]
pub unsafe extern "C" fn ec_game_free(game: *mut Game) {
    if !game.is_null() {
        drop(Box::from_raw(game));
    }
}

/// The game's state as JSON: board, legal moves with SAN, history, result, position command.
///
/// # Safety
/// `game` must be null or point to a live `Game`. Free the returned string with `ec_string_free`.
#[no_mangle]
pub unsafe extern "C" fn ec_game_state(game: *const Game) -> *mut c_char {
    match game.as_ref() {
        Some(g) => give(state_json(g)),
        None => std::ptr::null_mut(),
    }
}

/// Record a final PGN score only on a live board.
///
/// # Safety
/// `game` must be null or point to a live `Game`; `score` must be null or a valid NUL-terminated UTF-8 C string.
#[no_mangle]
pub unsafe extern "C" fn ec_game_record_score(game: *mut Game, score: *const c_char) -> bool {
    match (game.as_mut(), read(score)) {
        (Some(g), Some(token)) => g.record_score(&token),
        _ => false,
    }
}

/// Plays a move given in UCI notation. Returns whether it was legal and played.
///
/// # Safety
/// `game` must be null or point to a live `Game`; `uci` must be null or a valid NUL-terminated UTF-8 C string.
#[no_mangle]
pub unsafe extern "C" fn ec_game_play(game: *mut Game, uci: *const c_char) -> bool {
    match (game.as_mut(), read(uci)) {
        (Some(g), Some(u)) => g.play_uci(&u),
        _ => false,
    }
}

///
/// # Safety
/// `game` must be null or point to a live `Game`.
#[no_mangle]
pub unsafe extern "C" fn ec_game_undo(game: *mut Game) {
    if let Some(g) = game.as_mut() {
        g.undo();
    }
}

/// `color`: 0 white, 1 black.
///
/// # Safety
/// `game` must be null or point to a live `Game`.
#[no_mangle]
pub unsafe extern "C" fn ec_game_resign(game: *mut Game, color: u32) {
    if let Some(g) = game.as_mut() {
        g.resign((color & 1) as usize);
    }
}

///
/// # Safety
/// `game` must be null or point to a live `Game`.
#[no_mangle]
pub unsafe extern "C" fn ec_game_agree_draw(game: *mut Game) {
    if let Some(g) = game.as_mut() {
        g.agree_draw();
    }
}

/// A null move claims the current position. Invalid UTF-8 is never a current claim.
///
/// # Safety
/// `game` must be null or point to a live `Game`; `intended` must be null or a valid NUL-terminated UTF-8 C string.
#[no_mangle]
pub unsafe extern "C" fn ec_game_claim_draw(game: *mut Game, intended: *const c_char) -> bool {
    let Some(g) = game.as_mut() else { return false };
    if intended.is_null() {
        g.claim_draw(None)
    } else {
        read(intended).is_some_and(|uci| g.claim_draw(Some(&uci)))
    }
}

/// `color` ran out of time.
///
/// # Safety
/// `game` must be null or point to a live `Game`.
#[no_mangle]
pub unsafe extern "C" fn ec_game_flag(game: *mut Game, color: u32) {
    if let Some(g) = game.as_mut() {
        g.flag_fell((color & 1) as usize);
    }
}

/// Runs the procedure on a position command ("startpos moves …" or "fen … moves …") and
/// returns the decision as JSON, or null when there is no legal move. `time_ms` 0 means no
/// time limit; `use_book` plays book moves in the opening. Safe to call from any thread.
///
/// # Safety
/// `position` must be null or a valid NUL-terminated UTF-8 C string. Free the returned string with `ec_string_free`.
#[no_mangle]
pub unsafe extern "C" fn ec_decide(
    position: *const c_char,
    max_depth: u32,
    time_ms: u32,
    mate_moves: u32,
    use_book: bool,
) -> *mut c_char {
    let Some(board) = read(position).and_then(|p| Board::from_position_command(&p)) else {
        return std::ptr::null_mut();
    };
    match ProcedureEngine::new(limits(max_depth, time_ms, mate_moves, use_book)).decide(&board) {
        Some(d) => give(decision_json(&d)),
        None => std::ptr::null_mut(),
    }
}

/// Qualitative playing style: 0 balanced, 1 tactical, 2 positional, 3 beginner-friendly.
///
/// # Safety
/// `position` must be null or a valid NUL-terminated UTF-8 C string. Free the returned string with `ec_string_free`.
#[no_mangle]
pub unsafe extern "C" fn ec_decide_with_style(
    position: *const c_char,
    max_depth: u32,
    time_ms: u32,
    mate_moves: u32,
    use_book: bool,
    style: u32,
) -> *mut c_char {
    ec_decide_with_elo(position, max_depth, time_ms, mate_moves, use_book, style, 0)
}

/// Zero keeps the playing style's default strength.
///
/// # Safety
/// `position` must be null or a valid NUL-terminated UTF-8 C string. Free the returned string with `ec_string_free`.
#[no_mangle]
pub unsafe extern "C" fn ec_decide_with_elo(
    position: *const c_char,
    max_depth: u32,
    time_ms: u32,
    mate_moves: u32,
    use_book: bool,
    style: u32,
    elo: u32,
) -> *mut c_char {
    let Some(board) = read(position).and_then(|p| Board::from_position_command(&p)) else {
        return std::ptr::null_mut();
    };
    let mut engine = ProcedureEngine::new(limits_with_style(
        max_depth, time_ms, mate_moves, use_book, style,
    ));
    if elo != 0 {
        engine = engine.with_elo(elo);
    }
    match engine.decide(&board) {
        Some(d) => give(decision_json(&d)),
        None => std::ptr::null_mut(),
    }
}

/// Whether the engine, playing `color` (0 white, 1 black), accepts a draw in this position.
///
/// # Safety
/// `position` must be null or a valid NUL-terminated UTF-8 C string.
#[no_mangle]
pub unsafe extern "C" fn ec_accepts_draw(
    position: *const c_char,
    color: u32,
    depth: u32,
    time_ms: u32,
) -> bool {
    let Some(board) = read(position).and_then(|p| Board::from_position_command(&p)) else {
        return false;
    };
    ProcedureEngine::new(limits(depth, time_ms, 0, false)).accepts_draw(
        &board,
        (color & 1) as usize,
        depth,
    )
}

/// Whether `color` (0 white, 1 black) has enough material to checkmate in this FEN.
///
/// # Safety
/// `fen` must be null or a valid NUL-terminated UTF-8 C string.
#[no_mangle]
pub unsafe extern "C" fn ec_has_mating_material(fen: *const c_char, color: u32) -> bool {
    read(fen)
        .and_then(|f| Board::from_fen(&f).ok())
        .is_some_and(|b| b.has_mating_material((color & 1) as usize))
}

///
/// # Safety
/// `s` must be null or a pointer returned by this library that has not already been freed.
#[no_mangle]
pub unsafe extern "C" fn ec_string_free(s: *mut c_char) {
    if !s.is_null() {
        drop(CString::from_raw(s));
    }
}

#[no_mangle]
pub extern "C" fn ec_version() -> *const c_char {
    concat!(env!("CARGO_PKG_VERSION"), "\0").as_ptr() as *const c_char
}

/// Independent, fixed-budget feedback for one legal move at the given root.
///
/// # Safety
/// `position` and `uci` must be null or valid NUL-terminated UTF-8 C strings. Free the returned string with `ec_string_free`.
#[no_mangle]
pub unsafe extern "C" fn ec_move_quality(
    position: *const c_char,
    uci: *const c_char,
) -> *mut c_char {
    let result = read(position)
        .and_then(|p| Board::from_position_command(&p))
        .and_then(|mut b| crate::quality::assess(&mut b, &read(uci)?));
    match result {
        Some((label, loss, moment)) => give(format!(
            r#"{{"label":"{}","moment":"{}","loss":{}}}"#,
            label,
            moment,
            loss.map_or_else(|| "null".to_owned(), |v| v.to_string())
        )),
        None => std::ptr::null_mut(),
    }
}

/// Returns an owned diagnostic, or null for a consistent editor position.
///
/// # Safety
/// `fen` must be null or a valid NUL-terminated UTF-8 C string. Free the returned string with `ec_string_free`.
#[no_mangle]
pub unsafe extern "C" fn ec_setup_error(fen: *const c_char) -> *mut c_char {
    match crate::setup::validate(&read(fen).unwrap_or_default()) {
        Ok(()) => std::ptr::null_mut(),
        Err(reason) => give(reason),
    }
}

#[cfg(test)]
mod position_tests {
    use super::*;

    #[test]
    fn recorded_score_ends_game_until_undo() {
        let mut game = Game::new(START_FEN).unwrap();
        assert!(game.play_uci("e2e4"));
        assert!(!game.record_score("*"));
        let score = CString::new("1-0").unwrap();
        assert!(unsafe { ec_game_record_score(&mut game, score.as_ptr()) });
        assert!(state_json(&game).contains(r#""kind":"recorded","winner":"white""#));
        assert!(state_json(&game).contains(r#""legal":[]"#));
        assert!(!game.play_uci("e7e5"));
        assert!(!game.record_score("0-1"));
        game.agree_draw();
        assert_eq!(game.result().unwrap().winner(), Some(WHITE));
        game.undo();
        assert!(game.play_uci("e7e5"));
        assert!(game.record_score("1/2-1/2"));
        assert_eq!(game.result().unwrap().winner(), None);
    }

    #[test]
    fn state_reports_minor_plans_separately() {
        let game = Game::new("6k1/p7/8/4N1N1/8/8/8/4K3 w - - 0 1").unwrap();
        let state = state_json(&game);
        assert!(state
            .contains(r#""whiteMinorPlan":"White should try to keep the knights on e5 and g5"#));
        assert!(state.contains(r#""blackMinorPlan":null"#));
    }

    #[test]
    fn state_explains_only_unfinished_positions() {
        let mut game = Game::new(START_FEN).unwrap();
        assert!(state_json(&game).contains(r#""positionExplanation":"Neither side"#));
        assert!(game.play_uci("g1f3"));
        assert!(
            state_json(&game).contains(r#""positionExplanation":"White has the positional edge"#)
        );
        game.agree_draw();
        assert!(state_json(&game).contains(r#""positionExplanation":null"#));
    }
}
