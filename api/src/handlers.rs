//! Request validation and route handlers (independent of HTTP apart from the `Reply` shapes).
//!
//! [`route`] checks path, API key and method in that order and calls one handler per route. The
//! server is stateless: every request carries a starting position and moves, from which
//! `build_game` rebuilds the game. Unknown fields are errors, so that a misspelled option does
//! not go unnoticed.

use std::collections::BTreeMap;
use std::time::{Duration, Instant};

use epsilon_engine::procedure::{ProcedureEngine, ProcedureLimits};
use epsilon_engine::rules::PIECE_NAMES;
use epsilon_engine::{eval, ffi, validate_fen, Board, Game, Move, START_FEN};

use crate::json::{self, Json};
use crate::{
    AppState, HttpRequest, Reply, API_VERSION, DEFAULT_DEPTH, DEFAULT_MOVETIME_MS, MAX_BODY_BYTES,
    MAX_DEPTH, MAX_ELO, MAX_FEN_BYTES, MAX_MOVES, MAX_MOVETIME_MS, MAX_MOVE_BYTES, MAX_NODES,
    MIN_ELO,
};

/// The API contract, served as is.
const OPENAPI_JSON: &str = include_str!("../openapi.json");

/// An error for the client.
pub(crate) struct ApiError {
    /// HTTP status code.
    pub(crate) status: u16,
    /// Stable identifier for programs.
    pub(crate) code: &'static str,
    /// Explanation for people. It must not contain secrets.
    pub(crate) message: String,
}

impl ApiError {
    /// An error from its parts.
    fn new(status: u16, code: &'static str, message: impl Into<String>) -> Self {
        ApiError {
            status,
            code,
            message: message.into(),
        }
    }

    /// The request is malformed.
    fn bad_request(message: impl Into<String>) -> Self {
        Self::new(400, "invalid_request", message)
    }

    /// The starting position is malformed or impossible.
    fn invalid_fen(message: impl Into<String>) -> Self {
        Self::new(400, "invalid_fen", message)
    }

    /// A well-formed move is not legal.
    fn illegal_move(message: impl Into<String>) -> Self {
        Self::new(422, "illegal_move", message)
    }

    /// A move was sent after the end of the game.
    fn game_over() -> Self {
        Self::new(422, "game_over", "the game is already over")
    }

    /// No search slot is free.
    fn busy() -> Self {
        Self::new(429, "busy", "all search slots are busy; retry shortly")
    }

    /// The search took longer than the server allows.
    fn timeout() -> Self {
        Self::new(504, "timeout", "the search exceeded the server time limit")
    }

    /// The engine produced something unexpected.
    fn internal(message: impl Into<String>) -> Self {
        Self::new(500, "internal_error", message)
    }
}

/// Builds the JSON body that all errors share.
pub(crate) fn error_reply(status: u16, code: &str, message: &str) -> Reply {
    let body = json::to_string(&json::object([(
        "error",
        json::object([
            ("code", json::string(code)),
            ("message", json::string(message)),
        ]),
    )]));
    Reply { status, body }
}

/// Turns a handler's JSON into a reply with status 200.
fn reply(result: Result<Json, ApiError>) -> Result<Reply, ApiError> {
    result.map(|value| Reply::ok(json::to_string(&value)))
}

/// Checks the content type and size of the body and parses it.
fn parse_json_body(request: &HttpRequest) -> Result<Json, ApiError> {
    // Requiring this type also makes browsers send a preflight for cross-origin requests.
    let content_type = request
        .headers
        .get("content-type")
        .map(String::as_str)
        .unwrap_or("");
    let mime = content_type.split(';').next().unwrap_or("").trim();
    if !mime.eq_ignore_ascii_case("application/json") {
        return Err(ApiError::new(
            415,
            "unsupported_media_type",
            "Content-Type must be application/json",
        ));
    }
    if request.body.len() > MAX_BODY_BYTES {
        return Err(ApiError::new(
            413,
            "payload_too_large",
            format!("request body must not exceed {MAX_BODY_BYTES} bytes"),
        ));
    }
    if request.body.is_empty() {
        return Err(ApiError::bad_request("request body is required"));
    }
    let text = std::str::from_utf8(&request.body)
        .map_err(|_| ApiError::bad_request("request body is not UTF-8"))?;
    json::parse(text)
        .map_err(|error| ApiError::bad_request(format!("invalid JSON request body: {error}")))
}

/// Parses a body that has to be a JSON object. Handlers rely on this when they unwrap
/// `as_object`.
fn object_body(request: &HttpRequest) -> Result<Json, ApiError> {
    let value = parse_json_body(request)?;
    if value.as_object().is_none() {
        return Err(ApiError::bad_request("request body must be a JSON object"));
    }
    Ok(value)
}

/// Refuses fields that the route does not know.
fn check_keys(map: &BTreeMap<String, Json>, allowed: &[&str]) -> Result<(), ApiError> {
    for key in map.keys() {
        if !allowed.contains(&key.as_str()) {
            return Err(ApiError::bad_request(format!("unknown field {key:?}")));
        }
    }
    Ok(())
}

/// A string field. Missing and `null` mean the same.
fn optional_string(map: &BTreeMap<String, Json>, key: &str) -> Result<Option<String>, ApiError> {
    match map.get(key) {
        None | Some(Json::Null) => Ok(None),
        Some(Json::Str(value)) => Ok(Some(value.clone())),
        Some(_) => Err(ApiError::bad_request(format!("{key} must be a string"))),
    }
}

/// A whole number within an inclusive range. Missing and `null` mean the same.
fn optional_integer(
    map: &BTreeMap<String, Json>,
    key: &str,
    min: u64,
    max: u64,
) -> Result<Option<u64>, ApiError> {
    match map.get(key) {
        None | Some(Json::Null) => Ok(None),
        Some(Json::Num(number)) => {
            // Up to 9e15 an f64 represents every integer exactly.
            if !number.is_finite() || number.fract() != 0.0 || *number < 0.0 || *number > 9.0e15 {
                return Err(ApiError::bad_request(format!("{key} must be an integer")));
            }
            let value = *number as u64;
            if !(min..=max).contains(&value) {
                return Err(ApiError::bad_request(format!(
                    "{key} must be {min}..={max}"
                )));
            }
            Ok(Some(value))
        }
        Some(_) => Err(ApiError::bad_request(format!("{key} must be an integer"))),
    }
}

/// The list of moves. Missing and `null` mean the same.
fn optional_moves(map: &BTreeMap<String, Json>) -> Result<Option<Vec<String>>, ApiError> {
    match map.get("moves") {
        None | Some(Json::Null) => Ok(None),
        Some(Json::Arr(items)) => {
            if items.len() > MAX_MOVES {
                return Err(ApiError::bad_request(format!(
                    "moves must not contain more than {MAX_MOVES} entries"
                )));
            }
            let mut moves = Vec::with_capacity(items.len());
            for item in items {
                let Some(token) = item.as_str() else {
                    return Err(ApiError::bad_request("moves entries must be strings"));
                };
                moves.push(token.to_string());
            }
            Ok(Some(moves))
        }
        Some(_) => Err(ApiError::bad_request("moves must be an array of strings")),
    }
}

/// The game described by a request.
struct PositionInput {
    /// The game after all moves.
    game: Game,
    /// The starting position as given.
    start_fen: String,
}

/// Basic checks on a move before it is compared with the legal moves.
fn validate_move_token(token: &str) -> Result<(), ApiError> {
    if token.is_empty() {
        return Err(ApiError::bad_request("move tokens must not be empty"));
    }
    if token.len() > MAX_MOVE_BYTES {
        return Err(ApiError::bad_request(format!(
            "move tokens must not exceed {MAX_MOVE_BYTES} bytes"
        )));
    }
    if token.chars().any(|c| c.is_whitespace() || c.is_control()) {
        return Err(ApiError::bad_request(
            "move tokens must not contain whitespace or control characters",
        ));
    }
    Ok(())
}

/// Rebuilds a game from its starting position and moves.
fn build_game(fen: Option<&str>, moves: Option<&[String]>) -> Result<PositionInput, ApiError> {
    let start = fen.unwrap_or(START_FEN);
    if start.len() > MAX_FEN_BYTES {
        return Err(ApiError::invalid_fen(format!(
            "fen must not exceed {MAX_FEN_BYTES} bytes"
        )));
    }
    // The full check, not only the parser's: the engine assumes a possible position.
    validate_fen(start).map_err(ApiError::invalid_fen)?;
    let mut game = Game::new(start).ok_or_else(|| ApiError::invalid_fen("invalid FEN"))?;
    let moves = moves.unwrap_or(&[]);
    if moves.len() > MAX_MOVES {
        return Err(ApiError::bad_request(format!(
            "moves must not contain more than {MAX_MOVES} entries"
        )));
    }
    for token in moves {
        validate_move_token(token)?;
        if game.result().is_some() {
            return Err(ApiError::game_over());
        }
        let mv = resolve(&mut game, token)?;
        if !game.play(mv) {
            return Err(ApiError::illegal_move(format!(
                "illegal move {token:?} at ply {}",
                game.moves.len() + 1
            )));
        }
    }
    Ok(PositionInput {
        game,
        start_fen: start.to_string(),
    })
}

/// Finds the legal move written as `text`, in UCI or algebraic notation.
fn resolve(game: &mut Game, text: &str) -> Result<Move, ApiError> {
    let board = game.current_mut();
    // Accept castling written with zeros, 0-0.
    let san = text.replace('0', "O");
    for mv in board.legal_moves() {
        if mv.uci() == text {
            return Ok(mv);
        }
        let name = board.san(mv);
        // The signs for check and mate are optional.
        if name == san || name.trim_end_matches(['+', '#']) == san {
            return Ok(mv);
        }
    }
    Err(ApiError::illegal_move(format!(
        "illegal move {text:?} at ply {}",
        game.moves.len() + 1
    )))
}

/// The engine's description of a game, converted into this crate's JSON type.
fn state_json(game: &Game) -> Result<Json, ApiError> {
    json::parse(&ffi::state_json(game))
        .map_err(|_| ApiError::internal("engine state serialization failed"))
}

/// Describes a move that has not been played yet. `board` is the position before it.
fn move_json(board: &mut Board, mv: Move) -> Json {
    let promotion = match mv.promotion() {
        Some(kind) => json::string(PIECE_NAMES[kind]),
        None => Json::Null,
    };
    json::object([
        ("uci", json::string(mv.uci())),
        ("san", json::string(board.san(mv))),
        ("from", json::integer(mv.from() as i64)),
        ("to", json::integer(mv.to() as i64)),
        ("promotion", promotion),
        ("castle", Json::Bool(mv.is_castle())),
        ("enPassant", Json::Bool(mv.is_en_passant())),
    ])
}

/// Reads a body that contains only a position.
fn position_input(map: &BTreeMap<String, Json>) -> Result<PositionInput, ApiError> {
    check_keys(map, &["fen", "moves"])?;
    let fen = optional_string(map, "fen")?;
    let moves = optional_moves(map)?;
    build_game(fen.as_deref(), moves.as_deref())
}

/// Copies a field, or gives `null`.
fn field(value: &Json, key: &str) -> Json {
    value.get(key).cloned().unwrap_or(Json::Null)
}

/// Routes that stay readable without a key. They reveal nothing but the version and the
/// contract.
fn is_public(path: &str) -> bool {
    matches!(path, "/v1/health" | "/v1/openapi.json")
}

/// Whether the path exists. Preflight requests are answered only for existing routes.
pub(crate) fn is_route(path: &str) -> bool {
    is_public(path)
        || matches!(
            path,
            "/v1/position"
                | "/v1/legal-moves"
                | "/v1/move"
                | "/v1/analyze"
                | "/v1/bestmove"
                | "/v1/eval"
                | "/v1/pgn"
        )
}

/// Checks a request and calls its handler.
pub(crate) fn route(state: &AppState, request: &HttpRequest) -> Result<Reply, ApiError> {
    let path = request.path.as_str();
    if !is_route(path) {
        return Err(ApiError::new(404, "not_found", "route not found"));
    }
    if let Some(key) = state.config.api_key.as_ref().filter(|_| !is_public(path)) {
        let authorization = request.headers.get("authorization").map(String::as_str);
        if !key.accepts(authorization) {
            return Err(ApiError::new(
                401,
                "unauthorized",
                "a valid API key is required; send Authorization: Bearer <key>",
            ));
        }
    }
    let method = request.method.as_str();
    let allowed = if is_public(path) { "GET" } else { "POST" };
    if method != allowed {
        return Err(ApiError::new(
            405,
            "method_not_allowed",
            "method not allowed for this route",
        ));
    }
    match path {
        "/v1/health" => reply(health()),
        "/v1/openapi.json" => Ok(Reply::ok(OPENAPI_JSON.to_string())),
        "/v1/position" => reply(position(request)),
        "/v1/legal-moves" => reply(legal_moves(request)),
        "/v1/move" => reply(apply_move(request)),
        "/v1/analyze" => reply(analyze(state, request)),
        "/v1/bestmove" => reply(bestmove(state, request)),
        "/v1/eval" => reply(evaluate(request)),
        "/v1/pgn" => reply(pgn(request)),
        _ => unreachable!(),
    }
}

/// `GET /v1/health`
fn health() -> Result<Json, ApiError> {
    Ok(json::object([
        ("status", json::string("ok")),
        ("service", json::string("epsilon-api")),
        ("version", json::string(env!("CARGO_PKG_VERSION"))),
        ("apiVersion", json::string(API_VERSION)),
    ]))
}

/// `POST /v1/position`: the state after the given moves.
fn position(request: &HttpRequest) -> Result<Json, ApiError> {
    let value = object_body(request)?;
    let input = position_input(value.as_object().unwrap())?;
    state_json(&input.game)
}

/// `POST /v1/legal-moves`: the parts of the state needed to choose a move.
fn legal_moves(request: &HttpRequest) -> Result<Json, ApiError> {
    let value = object_body(request)?;
    let input = position_input(value.as_object().unwrap())?;
    let state = state_json(&input.game)?;
    Ok(json::object([
        ("fen", field(&state, "fen")),
        ("side", field(&state, "side")),
        ("inCheck", field(&state, "inCheck")),
        ("result", field(&state, "result")),
        ("legal", field(&state, "legal")),
        ("drawClaims", field(&state, "drawClaims")),
    ]))
}

/// `POST /v1/move`: plays one move and returns it with the new state.
fn apply_move(request: &HttpRequest) -> Result<Json, ApiError> {
    let value = object_body(request)?;
    let map = value.as_object().unwrap();
    check_keys(map, &["fen", "moves", "move"])?;
    let fen = optional_string(map, "fen")?;
    let moves = optional_moves(map)?;
    let mv_text = match map.get("move") {
        Some(Json::Str(text)) => text.as_str(),
        _ => {
            return Err(ApiError::bad_request(
                "move is required and must be a string",
            ))
        }
    };
    validate_move_token(mv_text)?;
    let mut input = build_game(fen.as_deref(), moves.as_deref())?;
    if input.game.result().is_some() {
        return Err(ApiError::game_over());
    }
    let mv = resolve(&mut input.game, mv_text)?;
    // Describe the move first, because its notation depends on the position before it.
    let played = {
        let board = input.game.current_mut();
        move_json(board, mv)
    };
    if !input.game.play(mv) {
        return Err(ApiError::game_over());
    }
    Ok(json::object([
        ("move", played),
        ("state", state_json(&input.game)?),
    ]))
}

/// `POST /v1/eval`: the static evaluation, term by term.
fn evaluate(request: &HttpRequest) -> Result<Json, ApiError> {
    let value = object_body(request)?;
    let input = position_input(value.as_object().unwrap())?;
    let board = input.game.current();
    json::parse(&eval::detailed_breakdown(board).to_json(board))
        .map_err(|_| ApiError::internal("engine eval serialization failed"))
}

/// `POST /v1/pgn`: the game as PGN text.
fn pgn(request: &HttpRequest) -> Result<Json, ApiError> {
    let value = object_body(request)?;
    let input = position_input(value.as_object().unwrap())?;
    let (text, result) = render_pgn(&input.game, &input.start_fen)?;
    Ok(json::object([
        ("pgn", json::string(text)),
        ("result", json::string(result)),
        ("startFen", json::string(input.start_fen)),
    ]))
}

/// Writes the game as PGN, the standard text format for chess games, and returns it with its
/// result.
fn render_pgn(game: &Game, start: &str) -> Result<(String, &'static str), ApiError> {
    let result = match game.result() {
        None => "*",
        Some(r) => match r.winner() {
            Some(0) => "1-0",
            Some(_) => "0-1",
            None => "1/2-1/2",
        },
    };
    let mut out = format!(
        "[Event \"Epsilon Chess\"]\n[Site \"?\"]\n[Date \"????.??.??\"]\n[Round \"?\"]\n[White \"?\"]\n[Black \"?\"]\n[Result \"{result}\"]\n"
    );
    // The format requires these two tags when the game does not begin from the standard
    // position.
    if start != START_FEN {
        out.push_str(&format!("[SetUp \"1\"]\n[FEN \"{start}\"]\n"));
    }
    out.push('\n');
    let initial = Board::from_fen(start).map_err(|_| ApiError::internal("validated FEN failed"))?;
    let mut line = String::new();
    for (i, san) in game.sans.iter().enumerate() {
        // Counts from White's first move, so even plies are White's even if Black starts.
        let ply = i + initial.side;
        let number = initial.fullmove as usize + ply / 2;
        let token = if ply % 2 == 0 {
            format!("{number}. {san}")
        } else if i == 0 {
            format!("{number}... {san}")
        } else {
            san.clone()
        };
        // Wrap well within the 80 columns that PGN export allows.
        if line.len() + token.len() + 1 > 70 {
            out.push_str(&line);
            out.push('\n');
            line.clear();
        }
        if !line.is_empty() {
            line.push(' ');
        }
        line.push_str(&token);
    }
    if !line.is_empty() {
        line.push(' ');
    }
    line.push_str(result);
    out.push_str(&line);
    out.push('\n');
    Ok((out, result))
}

/// Validated options of a search request.
struct SearchOptions {
    /// Depth, time and node limits.
    limits: ProcedureLimits,
    /// Target rating, or `None` for full strength.
    elo: Option<u32>,
}

/// Reads the search options and applies the defaults.
fn search_options(map: &BTreeMap<String, Json>) -> Result<SearchOptions, ApiError> {
    check_keys(
        map,
        &["fen", "moves", "depth", "movetimeMs", "nodes", "elo"],
    )?;
    let depth = optional_integer(map, "depth", 1, MAX_DEPTH as u64)?;
    let movetime_ms = optional_integer(map, "movetimeMs", 1, MAX_MOVETIME_MS as u64)?;
    let nodes = optional_integer(map, "nodes", 1, MAX_NODES)?;
    let elo = optional_integer(map, "elo", MIN_ELO as u64, MAX_ELO as u64)?;
    if depth.is_some() && movetime_ms.is_some() {
        return Err(ApiError::bad_request(
            "choose either depth or movetimeMs, not both",
        ));
    }
    let mut limits = ProcedureLimits::play();
    limits.use_book = false;
    // Every search has a node limit, even if the client only gives a depth.
    limits.node_limit = Some(nodes.unwrap_or(MAX_NODES));
    match (depth, movetime_ms) {
        (Some(depth), None) => {
            limits.max_depth = depth as u32;
            limits.time = None;
        }
        (None, Some(ms)) => {
            // Let the time decide, not the depth.
            limits.max_depth = 64;
            limits.time = Some(Duration::from_millis(ms));
        }
        (None, None) => {
            limits.max_depth = DEFAULT_DEPTH;
            limits.time = Some(Duration::from_millis(DEFAULT_MOVETIME_MS as u64));
        }
        (Some(_), Some(_)) => unreachable!("validated above"),
    }
    Ok(SearchOptions {
        limits,
        elo: elo.map(|value| value as u32),
    })
}

/// Runs one search within a slot. Returns `None` if there is no legal move.
fn run_search(
    state: &AppState,
    board: Board,
    options: SearchOptions,
) -> Result<Option<Json>, ApiError> {
    // Held until the function returns.
    let _permit = state.searches.try_acquire().ok_or_else(ApiError::busy)?;
    let started = Instant::now();
    let timeout = Duration::from_millis(state.config.request_timeout_ms);
    let mut limits = options.limits;
    // The engine counts whole milliseconds and may stop up to two early. The margin makes sure
    // that an interrupted search is always recognised as late below.
    limits.cutoff = Some(timeout + Duration::from_millis(2));
    let mut engine = ProcedureEngine::new(limits);
    if let Some(rating) = options.elo {
        engine = engine.with_elo(rating);
    }
    let decision = engine
        .decide(&board)
        .map(|value| ffi::decision_json(&value));
    // An interrupted search did not reach what the client asked for, so its result is discarded.
    if started.elapsed() >= timeout {
        return Err(ApiError::timeout());
    }
    match decision {
        Some(text) => json::parse(&text)
            .map(Some)
            .map_err(|_| ApiError::internal("engine decision serialization failed")),
        None => Ok(None),
    }
}

/// Reads a body with a position and search options.
fn search_request(request: &HttpRequest) -> Result<(PositionInput, SearchOptions), ApiError> {
    let value = object_body(request)?;
    let map = value.as_object().unwrap();
    let options = search_options(map)?;
    let fen = optional_string(map, "fen")?;
    let moves = optional_moves(map)?;
    let input = build_game(fen.as_deref(), moves.as_deref())?;
    Ok((input, options))
}

/// `POST /v1/analyze`: the state and the engine's decision with its explanation.
fn analyze(state: &AppState, request: &HttpRequest) -> Result<Json, ApiError> {
    let (input, options) = search_request(request)?;
    let decision = run_search(state, input.game.current().clone(), options)?;
    Ok(json::object([
        ("state", state_json(&input.game)?),
        ("decision", decision.unwrap_or(Json::Null)),
    ]))
}

/// `POST /v1/bestmove`: only the move, or "0000" if the game is over, with the state.
fn bestmove(state: &AppState, request: &HttpRequest) -> Result<Json, ApiError> {
    let (input, options) = search_request(request)?;
    let decision = run_search(state, input.game.current().clone(), options)?;
    let (bestmove, san) = match decision {
        Some(decision) => (
            decision
                .get("uci")
                .and_then(Json::as_str)
                .unwrap_or("0000")
                .to_string(),
            decision
                .get("san")
                .and_then(Json::as_str)
                .map(str::to_string),
        ),
        None => ("0000".to_string(), None),
    };
    Ok(json::object([
        ("bestmove", json::string(bestmove)),
        ("san", san.map(json::string).unwrap_or(Json::Null)),
        ("state", state_json(&input.game)?),
    ]))
}
