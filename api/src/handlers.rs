//! Request validation and route handlers (HTTP-independent apart from Reply shapes).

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

const OPENAPI_JSON: &str = include_str!("../openapi.json");

pub(crate) struct ApiError {
    pub(crate) status: u16,
    pub(crate) code: &'static str,
    pub(crate) message: String,
}

impl ApiError {
    fn new(status: u16, code: &'static str, message: impl Into<String>) -> Self {
        ApiError {
            status,
            code,
            message: message.into(),
        }
    }

    fn bad_request(message: impl Into<String>) -> Self {
        Self::new(400, "invalid_request", message)
    }

    fn invalid_fen(message: impl Into<String>) -> Self {
        Self::new(400, "invalid_fen", message)
    }

    fn illegal_move(message: impl Into<String>) -> Self {
        Self::new(422, "illegal_move", message)
    }

    fn game_over() -> Self {
        Self::new(422, "game_over", "the game is already over")
    }

    fn busy() -> Self {
        Self::new(429, "busy", "all search slots are busy; retry shortly")
    }

    fn timeout() -> Self {
        Self::new(504, "timeout", "the search exceeded the server time limit")
    }

    fn internal(message: impl Into<String>) -> Self {
        Self::new(500, "internal_error", message)
    }
}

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

fn reply(result: Result<Json, ApiError>) -> Result<Reply, ApiError> {
    result.map(|value| Reply::ok(json::to_string(&value)))
}

fn parse_json_body(request: &HttpRequest) -> Result<Json, ApiError> {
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

fn object_body(request: &HttpRequest) -> Result<Json, ApiError> {
    let value = parse_json_body(request)?;
    if value.as_object().is_none() {
        return Err(ApiError::bad_request("request body must be a JSON object"));
    }
    Ok(value)
}

fn check_keys(map: &BTreeMap<String, Json>, allowed: &[&str]) -> Result<(), ApiError> {
    for key in map.keys() {
        if !allowed.contains(&key.as_str()) {
            return Err(ApiError::bad_request(format!("unknown field {key:?}")));
        }
    }
    Ok(())
}

fn optional_string(map: &BTreeMap<String, Json>, key: &str) -> Result<Option<String>, ApiError> {
    match map.get(key) {
        None | Some(Json::Null) => Ok(None),
        Some(Json::Str(value)) => Ok(Some(value.clone())),
        Some(_) => Err(ApiError::bad_request(format!("{key} must be a string"))),
    }
}

fn optional_integer(
    map: &BTreeMap<String, Json>,
    key: &str,
    min: u64,
    max: u64,
) -> Result<Option<u64>, ApiError> {
    match map.get(key) {
        None | Some(Json::Null) => Ok(None),
        Some(Json::Num(number)) => {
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

struct PositionInput {
    game: Game,
    start_fen: String,
}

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

fn build_game(fen: Option<&str>, moves: Option<&[String]>) -> Result<PositionInput, ApiError> {
    let start = fen.unwrap_or(START_FEN);
    if start.len() > MAX_FEN_BYTES {
        return Err(ApiError::invalid_fen(format!(
            "fen must not exceed {MAX_FEN_BYTES} bytes"
        )));
    }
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

fn resolve(game: &mut Game, text: &str) -> Result<Move, ApiError> {
    let board = game.current_mut();
    let san = text.replace('0', "O");
    for mv in board.legal_moves() {
        if mv.uci() == text {
            return Ok(mv);
        }
        let name = board.san(mv);
        if name == san || name.trim_end_matches(['+', '#']) == san {
            return Ok(mv);
        }
    }
    Err(ApiError::illegal_move(format!(
        "illegal move {text:?} at ply {}",
        game.moves.len() + 1
    )))
}

fn state_json(game: &Game) -> Result<Json, ApiError> {
    json::parse(&ffi::state_json(game))
        .map_err(|_| ApiError::internal("engine state serialization failed"))
}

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

fn position_input(map: &BTreeMap<String, Json>) -> Result<PositionInput, ApiError> {
    check_keys(map, &["fen", "moves"])?;
    let fen = optional_string(map, "fen")?;
    let moves = optional_moves(map)?;
    build_game(fen.as_deref(), moves.as_deref())
}

fn field(value: &Json, key: &str) -> Json {
    value.get(key).cloned().unwrap_or(Json::Null)
}

/// Routes that stay readable without a key.
fn is_public(path: &str) -> bool {
    matches!(path, "/v1/health" | "/v1/openapi.json")
}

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

fn health() -> Result<Json, ApiError> {
    Ok(json::object([
        ("status", json::string("ok")),
        ("service", json::string("epsilon-api")),
        ("version", json::string(env!("CARGO_PKG_VERSION"))),
        ("apiVersion", json::string(API_VERSION)),
    ]))
}

fn position(request: &HttpRequest) -> Result<Json, ApiError> {
    let value = object_body(request)?;
    let input = position_input(value.as_object().unwrap())?;
    state_json(&input.game)
}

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

fn evaluate(request: &HttpRequest) -> Result<Json, ApiError> {
    let value = object_body(request)?;
    let input = position_input(value.as_object().unwrap())?;
    let board = input.game.current();
    json::parse(&eval::detailed_breakdown(board).to_json(board))
        .map_err(|_| ApiError::internal("engine eval serialization failed"))
}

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
    if start != START_FEN {
        out.push_str(&format!("[SetUp \"1\"]\n[FEN \"{start}\"]\n"));
    }
    out.push('\n');
    let initial = Board::from_fen(start).map_err(|_| ApiError::internal("validated FEN failed"))?;
    let mut line = String::new();
    for (i, san) in game.sans.iter().enumerate() {
        let ply = i + initial.side;
        let number = initial.fullmove as usize + ply / 2;
        let token = if ply % 2 == 0 {
            format!("{number}. {san}")
        } else if i == 0 {
            format!("{number}... {san}")
        } else {
            san.clone()
        };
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

struct SearchOptions {
    limits: ProcedureLimits,
    elo: Option<u32>,
}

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
    limits.node_limit = Some(nodes.unwrap_or(MAX_NODES));
    match (depth, movetime_ms) {
        (Some(depth), None) => {
            limits.max_depth = depth as u32;
            limits.time = None;
        }
        (None, Some(ms)) => {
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

fn run_search(
    state: &AppState,
    board: Board,
    options: SearchOptions,
) -> Result<Option<Json>, ApiError> {
    let _permit = state.searches.try_acquire().ok_or_else(ApiError::busy)?;
    let started = Instant::now();
    let mut engine = ProcedureEngine::new(options.limits);
    if let Some(rating) = options.elo {
        engine = engine.with_elo(rating);
    }
    let decision = engine
        .decide(&board)
        .map(|value| ffi::decision_json(&value));
    if started.elapsed() >= Duration::from_millis(state.config.request_timeout_ms) {
        return Err(ApiError::timeout());
    }
    match decision {
        Some(text) => json::parse(&text)
            .map(Some)
            .map_err(|_| ApiError::internal("engine decision serialization failed")),
        None => Ok(None),
    }
}

fn search_request(request: &HttpRequest) -> Result<(PositionInput, SearchOptions), ApiError> {
    let value = object_body(request)?;
    let map = value.as_object().unwrap();
    let options = search_options(map)?;
    let fen = optional_string(map, "fen")?;
    let moves = optional_moves(map)?;
    let input = build_game(fen.as_deref(), moves.as_deref())?;
    Ok((input, options))
}

fn analyze(state: &AppState, request: &HttpRequest) -> Result<Json, ApiError> {
    let (input, options) = search_request(request)?;
    let decision = run_search(state, input.game.current().clone(), options)?;
    Ok(json::object([
        ("state", state_json(&input.game)?),
        ("decision", decision.unwrap_or(Json::Null)),
    ]))
}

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
