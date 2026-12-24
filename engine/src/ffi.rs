//! C interface for the macOS app.
//!
//! Strings in and out are UTF-8, and complex results are JSON. The Swift side declares these
//! functions through the header in `include/`, which has to match the signatures here.
//!
//! # Ownership
//!
//! * A string returned by the library belongs to the caller and must be released with
//!   [`ec_string_free`]. The exception is [`ec_version`], which returns a static string.
//! * A game returned by [`ec_game_new`] must be released with [`ec_game_free`].
//! * Strings passed in are only read during the call, and the library keeps no pointer to them.
//!
//! # Threads
//!
//! The functions that take a position string share nothing and may run at the same time. A
//! `Game` has no lock, so calls on one game must not overlap.
//!
//! # Panics
//!
//! A panic cannot cross into C: it aborts the process.

use std::ffi::{c_char, CStr, CString};
use std::time::Duration;

use crate::board::{Board, START_FEN};
use crate::game::Game;
use crate::procedure::{Decision, PlayingStyle, ProcedureEngine, ProcedureLimits};
use crate::rules::PIECE_NAMES;
use crate::types::*;

/// Quotes and escapes a string for JSON.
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

/// Hands a string over to the caller as a C string. Returns null if it contains a NUL byte.
fn give(s: String) -> *mut c_char {
    CString::new(s)
        .map(CString::into_raw)
        .unwrap_or(std::ptr::null_mut())
}

/// Copies a C string. Returns `None` for null or invalid UTF-8.
///
/// # Safety
///
/// `s` must be null or point to a NUL-terminated string that stays valid during the call.
unsafe fn read(s: *const c_char) -> Option<String> {
    if s.is_null() {
        return None;
    }
    // SAFETY: `s` is not null, and the caller guarantees that it is NUL-terminated. The text is
    // copied, so nothing outlives the call.
    CStr::from_ptr(s).to_str().ok().map(str::to_owned)
}

/// JSON name of a color.
fn color_key(c: usize) -> &'static str {
    if c == WHITE {
        "white"
    } else {
        "black"
    }
}

/// One legal move as JSON, with its origin and target squares as 0 to 63.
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

/// The whole state of a game as JSON, as returned by [`ec_game_state`].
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
    // A finished game offers no moves, claims or positional reading.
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

/// A decision with its explanation as JSON, as returned by [`ec_decide`].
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

/// Search limits with the balanced style.
fn limits(max_depth: u32, time_ms: u32, mate_moves: u32, use_book: bool) -> ProcedureLimits {
    limits_with_style(max_depth, time_ms, mate_moves, use_book, 0)
}

/// Converts the C parameters to search limits. A `time_ms` of 0 means no time limit.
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
        cutoff: None,
        node_limit: None,
        mate_moves,
        style: PlayingStyle::from_code(style),
    }
}

/// A new game from a FEN, or the standard start when `fen` is null or empty. Null if the FEN is
/// invalid or
/// its position is impossible. [`ec_setup_error`] gives the reason.
///
/// # Safety
///
/// `fen` must be null or point to a valid NUL-terminated UTF-8 C string. Free the returned
/// pointer with `ec_game_free`.
#[no_mangle]
pub unsafe extern "C" fn ec_game_new(fen: *const c_char) -> *mut Game {
    let fen = read(fen)
        .filter(|s| !s.trim().is_empty())
        .unwrap_or_else(|| START_FEN.to_string());
    match Game::new(&fen) {
        // Give up ownership; `ec_game_free` takes it back.
        Some(g) => Box::into_raw(Box::new(g)),
        None => std::ptr::null_mut(),
    }
}

/// Releases a game. Null is ignored.
///
/// # Safety
///
/// `game` must be null or a live pointer returned by `ec_game_new` that has not already been
/// freed.
#[no_mangle]
pub unsafe extern "C" fn ec_game_free(game: *mut Game) {
    if !game.is_null() {
        // SAFETY: the pointer came from `Box::into_raw` in `ec_game_new`, and the caller
        // guarantees that this is the only time it is freed.
        drop(Box::from_raw(game));
    }
}

/// The game's state as JSON: board, legal moves with SAN, history, result, position command.
///
/// # Safety
///
/// `game` must be null or point to a live `Game`. Free the returned string with
/// `ec_string_free`.
#[no_mangle]
pub unsafe extern "C" fn ec_game_state(game: *const Game) -> *mut c_char {
    match game.as_ref() {
        Some(g) => give(state_json(g)),
        None => std::ptr::null_mut(),
    }
}

/// Records a final PGN score. Returns false if the game is already over or the score is
/// unknown.
///
/// # Safety
///
/// `game` must be null or point to a live `Game`; `score` must be null or a valid
/// NUL-terminated UTF-8 C string.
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
///
/// `game` must be null or point to a live `Game`; `uci` must be null or a valid NUL-terminated
/// UTF-8 C string.
#[no_mangle]
pub unsafe extern "C" fn ec_game_play(game: *mut Game, uci: *const c_char) -> bool {
    match (game.as_mut(), read(uci)) {
        (Some(g), Some(u)) => g.play_uci(&u),
        _ => false,
    }
}

/// Takes back the last move, or first an off-board result such as a resignation.
///
/// # Safety
///
/// `game` must be null or point to a live `Game`.
#[no_mangle]
pub unsafe extern "C" fn ec_game_undo(game: *mut Game) {
    if let Some(g) = game.as_mut() {
        g.undo();
    }
}

/// `color` resigns: 0 white, 1 black.
///
/// # Safety
///
/// `game` must be null or point to a live `Game`.
#[no_mangle]
pub unsafe extern "C" fn ec_game_resign(game: *mut Game, color: u32) {
    if let Some(g) = game.as_mut() {
        // Only the lowest bit is used, so a bad value cannot index out of bounds.
        g.resign((color & 1) as usize);
    }
}

/// Ends the game as a draw by agreement.
///
/// # Safety
///
/// `game` must be null or point to a live `Game`.
#[no_mangle]
pub unsafe extern "C" fn ec_game_agree_draw(game: *mut Game) {
    if let Some(g) = game.as_mut() {
        g.agree_draw();
    }
}

/// Claims a draw and returns whether the claim was correct. `intended` is the UCI move the
/// player declares, or null to claim on the current position. Invalid UTF-8 is never treated as
/// a claim on the current position.
///
/// # Safety
///
/// `game` must be null or point to a live `Game`; `intended` must be null or a valid
/// NUL-terminated UTF-8 C string.
#[no_mangle]
pub unsafe extern "C" fn ec_game_claim_draw(game: *mut Game, intended: *const c_char) -> bool {
    let Some(g) = game.as_mut() else { return false };
    if intended.is_null() {
        g.claim_draw(None)
    } else {
        read(intended).is_some_and(|uci| g.claim_draw(Some(&uci)))
    }
}

/// `color` ran out of time: 0 white, 1 black.
///
/// # Safety
///
/// `game` must be null or point to a live `Game`.
#[no_mangle]
pub unsafe extern "C" fn ec_game_flag(game: *mut Game, color: u32) {
    if let Some(g) = game.as_mut() {
        g.flag_fell((color & 1) as usize);
    }
}

/// Runs the procedure on a position command ("startpos moves …" or "fen … moves …") and returns
/// the decision as JSON, or null when there is no legal move or the command is invalid.
///
/// `max_depth` is in plies. `time_ms` 0 means no time limit. `mate_moves` limits the search for
/// mates by checks. `use_book` plays book moves in the opening. Safe to call from any thread.
/// It blocks until the search ends.
///
/// # Safety
///
/// `position` must be null or a valid NUL-terminated UTF-8 C string. Free the returned string
/// with `ec_string_free`.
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

/// [`ec_decide`] with a qualitative playing style: 0 balanced, 1 tactical, 2 positional, 3
/// beginner-friendly.
///
/// # Safety
///
/// `position` must be null or a valid NUL-terminated UTF-8 C string. Free the returned string
/// with `ec_string_free`.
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

/// [`ec_decide_with_style`] with a target Elo. Zero keeps the playing style's default strength.
///
/// # Safety
///
/// `position` must be null or a valid NUL-terminated UTF-8 C string. Free the returned string
/// with `ec_string_free`.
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

/// Whether the engine, playing `color` (0 white, 1 black), accepts a draw in this position. An
/// invalid position counts as a refusal.
///
/// # Safety
///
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

/// Whether `color` (0 white, 1 black) has enough material to checkmate in this FEN. False if the
/// FEN is invalid or its position is impossible.
///
/// # Safety
///
/// `fen` must be null or a valid NUL-terminated UTF-8 C string.
#[no_mangle]
pub unsafe extern "C" fn ec_has_mating_material(fen: *const c_char, color: u32) -> bool {
    read(fen)
        .and_then(|f| crate::setup::playable(&f).ok())
        .is_some_and(|b| b.has_mating_material((color & 1) as usize))
}

/// Releases a string returned by this library. Null is ignored. Do not pass the result of
/// [`ec_version`].
///
/// # Safety
///
/// `s` must be null or a pointer returned by this library that has not already been freed.
#[no_mangle]
pub unsafe extern "C" fn ec_string_free(s: *mut c_char) {
    if !s.is_null() {
        // SAFETY: every owned string comes from `CString::into_raw` in `give`, and the caller
        // guarantees that this is the only time it is freed.
        drop(CString::from_raw(s));
    }
}

/// The engine's version as a static string that must not be freed.
#[no_mangle]
pub extern "C" fn ec_version() -> *const c_char {
    // The literal carries its own NUL terminator, as C expects.
    concat!(env!("CARGO_PKG_VERSION"), "\0").as_ptr() as *const c_char
}

/// Independent, fixed-budget feedback for one legal move at the given root, as JSON with a
/// label, the loss in centipawns and a commentary cue. Null if the input is invalid or there is
/// nothing to judge.
///
/// # Safety
///
/// `position` and `uci` must be null or valid NUL-terminated UTF-8 C strings. Free the returned
/// string with `ec_string_free`.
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

/// Checks a position from the editor. Returns an owned diagnostic, or null if the position is
/// consistent.
///
/// # Safety
///
/// `fen` must be null or a valid NUL-terminated UTF-8 C string. Free the returned string with
/// `ec_string_free`.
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

    /// An imported score ends the game, and undo removes the score before any move.
    #[test]
    fn recorded_score_ends_game_until_undo() {
        let mut game = Game::new(START_FEN).unwrap();
        assert!(game.play_uci("e2e4"));
        assert!(!game.record_score("*"));
        let score = CString::new("1-0").unwrap();
        // SAFETY: both pointers come from live local values that outlast the call.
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

    /// Each side's minor-piece advice has its own JSON field.
    #[test]
    fn state_reports_minor_plans_separately() {
        let game = Game::new("6k1/p7/8/4N1N1/8/8/8/4K3 w - - 0 1").unwrap();
        let state = state_json(&game);
        assert!(state
            .contains(r#""whiteMinorPlan":"White should try to keep the knights on e5 and g5"#));
        assert!(state.contains(r#""blackMinorPlan":null"#));
    }

    /// A finished game carries no explanation of the position.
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
