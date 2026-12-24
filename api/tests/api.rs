//! End-to-end tests over real TCP connections, each against its own server on a free port.
//!
//! They compare responses with the schemas in `openapi.json`, so that server and contract
//! cannot drift apart.

use std::collections::{BTreeMap, BTreeSet};
use std::io::{Read, Write};
use std::net::{SocketAddr, TcpStream};
use std::time::Duration;

use epsilon_api::json::{self, Json as Value};
use epsilon_api::{serve, AllowedOrigins, ApiKey, Config};

/// Converts Rust values to JSON for the `json!` macro.
trait IntoTestJson {
    fn into_json(self) -> Value;
}

impl IntoTestJson for Value {
    fn into_json(self) -> Value {
        self
    }
}
impl IntoTestJson for &str {
    fn into_json(self) -> Value {
        Value::Str(self.to_string())
    }
}
impl IntoTestJson for String {
    fn into_json(self) -> Value {
        Value::Str(self)
    }
}
impl IntoTestJson for bool {
    fn into_json(self) -> Value {
        Value::Bool(self)
    }
}
impl IntoTestJson for i32 {
    fn into_json(self) -> Value {
        Value::Num(self as f64)
    }
}
impl IntoTestJson for i64 {
    fn into_json(self) -> Value {
        Value::Num(self as f64)
    }
}
impl<T: IntoTestJson, const N: usize> IntoTestJson for [T; N] {
    fn into_json(self) -> Value {
        Value::Arr(self.into_iter().map(IntoTestJson::into_json).collect())
    }
}
impl<T: IntoTestJson> IntoTestJson for Vec<T> {
    fn into_json(self) -> Value {
        Value::Arr(self.into_iter().map(IntoTestJson::into_json).collect())
    }
}

/// Function form of the conversion, for use inside the macro.
fn value<T: IntoTestJson>(value: T) -> Value {
    value.into_json()
}

/// Builds request bodies in JSON notation. Nested objects need their own `json!`.
macro_rules! json {
    ({}) => {
        Value::Obj(BTreeMap::new())
    };
    ({ $($key:literal : $val:expr),* $(,)? }) => {{
        let mut map = BTreeMap::new();
        $(
            map.insert($key.to_string(), value($val));
        )*
        Value::Obj(map)
    }};
    ($val:expr) => {
        value($val)
    };
}

/// A running server. Its thread ends with the test process.
struct Server {
    addr: SocketAddr,
}

impl Server {
    /// Starts a server on a port chosen by the system.
    fn start(mut config: Config) -> Self {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").expect("bind ephemeral");
        let addr = listener.local_addr().expect("local addr");
        config.bind = addr.to_string();
        std::thread::spawn(move || {
            let _ = serve(listener, config);
        });
        Server { addr }
    }

    /// A server with the default configuration.
    fn default() -> Self {
        Self::start(Config::default())
    }
}

/// A parsed response, with header names in lower case.
struct Response {
    status: u16,
    headers: BTreeMap<String, String>,
    body: Vec<u8>,
}

impl Response {
    /// The body as JSON. Panics with the text if it is not.
    fn json(&self) -> Value {
        let parse = std::str::from_utf8(&self.body)
            .map_err(|error| error.to_string())
            .and_then(json::parse);
        parse.unwrap_or_else(|error| {
            panic!(
                "response was not JSON ({error}): {}",
                String::from_utf8_lossy(&self.body)
            )
        })
    }

    /// The body as text.
    fn text(&self) -> String {
        String::from_utf8_lossy(&self.body).into_owned()
    }
}

/// Sends a request without extra headers.
fn send(
    server: &Server,
    method: &str,
    path: &str,
    content_type: Option<&str>,
    body: Option<&str>,
) -> Response {
    send_headers(server, method, path, content_type, body, &[])
}

/// Sends a request, waits for the server to close the connection and parses the response.
fn send_headers(
    server: &Server,
    method: &str,
    path: &str,
    content_type: Option<&str>,
    body: Option<&str>,
    extra: &[(&str, &str)],
) -> Response {
    let mut stream = TcpStream::connect(server.addr).expect("connect");
    stream
        .set_read_timeout(Some(Duration::from_secs(20)))
        .unwrap();
    let mut request = format!(
        "{method} {path} HTTP/1.1\r\nHost: {}\r\nConnection: close\r\n",
        server.addr
    );
    if let Some(ct) = content_type {
        request.push_str(&format!("Content-Type: {ct}\r\n"));
    }
    if let Some(body) = body {
        request.push_str(&format!("Content-Length: {}\r\n", body.len()));
    }
    for (name, value) in extra {
        request.push_str(&format!("{name}: {value}\r\n"));
    }
    request.push_str("\r\n");
    if let Some(body) = body {
        request.push_str(body);
    }
    stream.write_all(request.as_bytes()).expect("write request");
    let mut raw = Vec::new();
    stream.read_to_end(&mut raw).expect("read response");
    let split = raw
        .windows(4)
        .position(|w| w == b"\r\n\r\n")
        .expect("http headers");
    let head = String::from_utf8_lossy(&raw[..split]);
    let mut lines = head.split("\r\n");
    let status = lines
        .next()
        .and_then(|line| line.split_whitespace().nth(1))
        .and_then(|code| code.parse::<u16>().ok())
        .expect("status code");
    let mut headers = BTreeMap::new();
    for line in lines {
        if let Some((name, value)) = line.split_once(':') {
            headers.insert(name.trim().to_ascii_lowercase(), value.trim().to_string());
        }
    }
    Response {
        status,
        headers,
        body: raw[split + 4..].to_vec(),
    }
}

/// Sends a JSON body with POST.
fn post_json(server: &Server, path: &str, body: Value) -> Response {
    send(
        server,
        "POST",
        path,
        Some("application/json"),
        Some(&body.to_string()),
    )
}

/// The code of an error response, or an empty string.
fn error_code(response: &Response) -> String {
    response.json()["error"]["code"]
        .as_str()
        .unwrap_or("")
        .to_string()
}

/// Every route with its method. The router, the contract and the documentation have to agree
/// with this list.
const EXPECTED_ROUTES: &[(&str, &str)] = &[
    ("/v1/health", "get"),
    ("/v1/openapi.json", "get"),
    ("/v1/position", "post"),
    ("/v1/legal-moves", "post"),
    ("/v1/move", "post"),
    ("/v1/analyze", "post"),
    ("/v1/bestmove", "post"),
    ("/v1/eval", "post"),
    ("/v1/pgn", "post"),
];

/// Checks that every `$ref` in the contract points to something.
fn assert_refs_exist(spec: &Value, value: &Value) {
    match value {
        Value::Obj(map) => {
            if let Some(Value::Str(reference)) = map.get("$ref") {
                assert!(reference.starts_with("#/"), "unexpected ref {reference}");
                let mut current = spec;
                for part in reference.trim_start_matches("#/").split('/') {
                    current = current
                        .get(part)
                        .unwrap_or_else(|| panic!("broken OpenAPI ref {reference}"));
                }
            }
            for child in map.values() {
                assert_refs_exist(spec, child);
            }
        }
        Value::Arr(items) => {
            for item in items {
                assert_refs_exist(spec, item);
            }
        }
        _ => {}
    }
}

/// The contract is served unchanged and describes exactly the expected routes.
#[test]
fn health_and_openapi_contract_cover_the_server() {
    let server = Server::default();
    let health = send(&server, "GET", "/v1/health", None, None);
    assert_eq!(health.status, 200);
    assert_eq!(health.headers["content-type"], "application/json");
    let health_json = health.json();
    assert_eq!(health_json["status"], "ok");
    assert_eq!(health_json["service"], "epsilon-api");
    assert_eq!(health_json["apiVersion"], "v1");
    assert_eq!(health_json["version"], env!("CARGO_PKG_VERSION"));

    let response = send(&server, "GET", "/v1/openapi.json", None, None);
    assert_eq!(response.status, 200);
    assert_eq!(response.text(), include_str!("../openapi.json"));
    let spec = response.json();
    assert!(spec["openapi"].as_str().unwrap().starts_with("3.1."));
    assert_eq!(spec["info"]["title"], "Epsilon Chess API");
    assert_eq!(spec["info"]["version"], "1.0.0");
    assert_refs_exist(&spec, &spec);

    let mut routes = BTreeSet::new();
    let mut operation_ids = BTreeSet::new();
    for (path, item) in spec["paths"].as_object().unwrap() {
        for (method, operation) in item.as_object().unwrap() {
            routes.insert((path.clone(), method.clone()));
            let id = operation["operationId"].as_str().expect("operationId");
            assert!(
                operation_ids.insert(id.to_string()),
                "duplicate operationId {id}"
            );
            assert!(
                operation["responses"]["200"].is_object(),
                "{method} {path} lacks 200"
            );
        }
    }
    let expected: BTreeSet<(String, String)> = EXPECTED_ROUTES
        .iter()
        .map(|(path, method)| (path.to_string(), method.to_string()))
        .collect();
    assert_eq!(routes, expected);
    assert_eq!(
        routes.len(),
        9,
        "keep docs/api.md, OpenAPI paths and the router in sync"
    );
}

/// The required fields of a schema.
fn schema_required(spec: &Value, name: &str) -> BTreeSet<String> {
    spec["components"]["schemas"][name]["required"]
        .as_array()
        .unwrap_or_else(|| panic!("schema {name} lacks required"))
        .iter()
        .map(|value| value.as_str().unwrap().to_string())
        .collect()
}

/// The field names of an object.
fn object_keys(value: &Value) -> BTreeSet<String> {
    value.as_object().expect("object").keys().cloned().collect()
}

/// The contract from the repository.
fn load_spec() -> Value {
    json::parse(include_str!("../openapi.json")).unwrap()
}

/// Valid positions, and each kind of invalid input with its status and code.
#[test]
fn position_route_matches_schema_and_validates_input() {
    let server = Server::default();
    let spec = load_spec();
    let response = post_json(&server, "/v1/position", json!({}));
    assert_eq!(response.status, 200);
    let state = response.json();
    assert_eq!(object_keys(&state), schema_required(&spec, "PositionState"));
    assert_eq!(
        state["fen"],
        "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
    );
    assert_eq!(state["side"], "white");
    assert_eq!(state["inCheck"], false);
    assert_eq!(state["board"].as_array().unwrap().len(), 64);
    assert_eq!(state["legal"].as_array().unwrap().len(), 20);
    assert_eq!(
        object_keys(&state["legal"][0]),
        schema_required(&spec, "Move")
    );

    let replay = post_json(
        &server,
        "/v1/position",
        json!({"moves": ["e4", "e7e5", "Nf3"]}),
    );
    assert_eq!(replay.status, 200);
    let replayed = replay.json();
    assert_eq!(replayed["history"].as_array().unwrap().len(), 3);
    assert_eq!(
        replayed["position"],
        "fen rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1 moves e2e4 e7e5 g1f3"
    );

    for (body, code, status) in [
        (json!({"fen": "bad"}), "invalid_fen", 400),
        (json!({"moves": ["e4", "e5", "e4"]}), "illegal_move", 422),
        (
            json!({"moves": ["f3", "e5", "g4", "Qh4#", "e4"]}),
            "game_over",
            422,
        ),
        (
            json!({"moves": ["e4", "not a move"]}),
            "invalid_request",
            400,
        ),
        (json!({"unknown": true}), "invalid_request", 400),
        (json!({"moves": vec!["e4"; 257]}), "invalid_request", 400),
        (json!({"fen": "x".repeat(129)}), "invalid_fen", 400),
    ] {
        let response = post_json(&server, "/v1/position", body);
        assert_eq!(
            response.status,
            status,
            "{response:?}",
            response = response.text()
        );
        assert_eq!(error_code(&response), code);
        assert!(response.json()["error"]["message"].is_string());
    }

    let no_type = send(&server, "POST", "/v1/position", None, Some("{}"));
    assert_eq!(no_type.status, 415);
    assert_eq!(error_code(&no_type), "unsupported_media_type");
    let bad_json = send(
        &server,
        "POST",
        "/v1/position",
        Some("application/json"),
        Some("{"),
    );
    assert_eq!(bad_json.status, 400);
    assert_eq!(error_code(&bad_json), "invalid_request");
    let huge = format!("{{\"fen\":\"{}\"}}", "x".repeat(33_000));
    let too_large = send(
        &server,
        "POST",
        "/v1/position",
        Some("application/json"),
        Some(&huge),
    );
    assert_eq!(too_large.status, 413);
    assert_eq!(error_code(&too_large), "payload_too_large");
}

/// Responses contain exactly the documented fields.
#[test]
fn legal_moves_move_and_eval_routes() {
    let server = Server::default();
    let spec = load_spec();
    let legal = post_json(&server, "/v1/legal-moves", json!({}));
    assert_eq!(legal.status, 200);
    let legal_json = legal.json();
    assert_eq!(
        object_keys(&legal_json),
        schema_required(&spec, "LegalMovesResponse")
    );
    assert_eq!(legal_json["legal"].as_array().unwrap().len(), 20);
    assert_eq!(
        object_keys(&legal_json["legal"][0]),
        schema_required(&spec, "Move")
    );

    let played = post_json(&server, "/v1/move", json!({"moves": ["e4"], "move": "e5"}));
    assert_eq!(played.status, 200);
    let played_json = played.json();
    assert_eq!(
        object_keys(&played_json),
        schema_required(&spec, "MoveResponse")
    );
    assert_eq!(played_json["move"]["san"], "e5");
    assert_eq!(played_json["move"]["uci"], "e7e5");
    assert_eq!(played_json["state"]["history"].as_array().unwrap().len(), 2);
    assert_eq!(
        object_keys(&played_json["state"]),
        schema_required(&spec, "PositionState")
    );

    let illegal = post_json(&server, "/v1/move", json!({"move": "e5"}));
    assert_eq!(illegal.status, 422);
    assert_eq!(error_code(&illegal), "illegal_move");
    let finished = post_json(
        &server,
        "/v1/move",
        json!({"moves": ["f3", "e5", "g4", "Qh4#"], "move": "e4"}),
    );
    assert_eq!(finished.status, 422);
    assert_eq!(error_code(&finished), "game_over");

    let eval = post_json(&server, "/v1/eval", json!({}));
    assert_eq!(eval.status, 200);
    let eval_json = eval.json();
    assert_eq!(
        object_keys(&eval_json),
        schema_required(&spec, "EvalBreakdown")
    );
    assert_eq!(eval_json["evalKind"], "classical-only");
    assert_eq!(eval_json["sideToMove"], "white");
    assert_eq!(eval_json["maxPhase"], 24);
    assert_eq!(
        object_keys(&eval_json["terms"]),
        schema_required(&spec, "EvalTerms")
    );
    assert_eq!(eval_json["terms"]["material"]["net"], json!([0, 0]));
    let bad_eval = post_json(&server, "/v1/eval", json!({"fen": "not a fen"}));
    assert_eq!(bad_eval.status, 400);
    assert_eq!(error_code(&bad_eval), "invalid_fen");
}

/// Search routes and PGN export, including finished games and every option out of range.
#[test]
fn analyze_bestmove_and_pgn_routes() {
    let server = Server::default();
    let spec = load_spec();
    let fen = "6k1/5ppp/8/8/8/8/5PPP/R5K1 w - - 0 1";

    let analyzed = post_json(&server, "/v1/analyze", json!({"fen": fen, "depth": 3}));
    assert_eq!(analyzed.status, 200);
    let analyzed_json = analyzed.json();
    assert_eq!(
        object_keys(&analyzed_json),
        schema_required(&spec, "AnalyzeResponse")
    );
    assert_eq!(analyzed_json["decision"]["uci"], "a1a8");
    assert_eq!(analyzed_json["decision"]["san"], "Ra8#");
    assert_eq!(
        object_keys(&analyzed_json["decision"]),
        schema_required(&spec, "Decision")
    );
    assert_eq!(
        object_keys(&analyzed_json["decision"]["notes"][0]),
        schema_required(&spec, "StepNote")
    );
    assert_eq!(
        object_keys(&analyzed_json["state"]),
        schema_required(&spec, "PositionState")
    );

    let checkmate = post_json(
        &server,
        "/v1/analyze",
        json!({"moves": ["f3", "e5", "g4", "Qh4#"], "depth": 2}),
    );
    assert_eq!(checkmate.status, 200);
    assert_eq!(checkmate.json()["decision"], Value::Null);

    let best = post_json(
        &server,
        "/v1/bestmove",
        json!({"fen": fen, "depth": 3, "nodes": 500_000}),
    );
    assert_eq!(best.status, 200);
    let best_json = best.json();
    assert_eq!(
        object_keys(&best_json),
        schema_required(&spec, "BestMoveResponse")
    );
    assert_eq!(best_json["bestmove"], "a1a8");
    assert_eq!(best_json["san"], "Ra8#");
    let searched = post_json(&server, "/v1/position", json!({"fen": fen}));
    assert_eq!(searched.status, 200);
    let searched_json = searched.json();
    assert_eq!(best_json["state"], searched_json);
    assert_eq!(best_json["state"]["fen"], fen);
    assert_eq!(best_json["state"]["side"], "white");
    assert_eq!(best_json["state"]["history"].as_array().unwrap().len(), 0);
    assert_eq!(best_json["state"]["result"], Value::Null);
    let finished = post_json(
        &server,
        "/v1/bestmove",
        json!({"moves": ["f3", "e5", "g4", "Qh4#"], "depth": 2}),
    );
    assert_eq!(finished.status, 200);
    let finished_json = finished.json();
    assert_eq!(finished_json["bestmove"], "0000");
    assert_eq!(finished_json["san"], Value::Null);
    let finished_position = post_json(
        &server,
        "/v1/position",
        json!({"moves": ["f3", "e5", "g4", "Qh4#"]}),
    );
    assert_eq!(finished_json["state"], finished_position.json());

    for body in [
        json!({"depth": 0}),
        json!({"depth": 17}),
        json!({"movetimeMs": 0}),
        json!({"movetimeMs": 30001}),
        json!({"nodes": 0}),
        json!({"nodes": 2_000_001}),
        json!({"elo": 999}),
        json!({"elo": 2401}),
        json!({"depth": 2, "movetimeMs": 100}),
    ] {
        let response = post_json(&server, "/v1/analyze", body.clone());
        assert_eq!(response.status, 400, "{body}");
        assert_eq!(error_code(&response), "invalid_request");
        let best_response = post_json(&server, "/v1/bestmove", body.clone());
        assert_eq!(best_response.status, 400, "{body}");
        assert_eq!(error_code(&best_response), "invalid_request");
    }
    let illegal = post_json(&server, "/v1/analyze", json!({"moves": ["e4", "e4"]}));
    assert_eq!(illegal.status, 422);
    assert_eq!(error_code(&illegal), "illegal_move");

    let pgn = post_json(
        &server,
        "/v1/pgn",
        json!({"moves": ["f3", "e5", "g4", "Qh4#"]}),
    );
    assert_eq!(pgn.status, 200);
    let pgn_json = pgn.json();
    assert_eq!(
        object_keys(&pgn_json),
        schema_required(&spec, "PgnResponse")
    );
    assert_eq!(pgn_json["result"], "0-1");
    assert!(pgn_json["pgn"]
        .as_str()
        .unwrap()
        .contains("1. f3 e5 2. g4 Qh4# 0-1"));
    assert!(pgn_json["pgn"]
        .as_str()
        .unwrap()
        .contains("[Result \"0-1\"]"));

    let black_start = "4k3/6pp/2P5/8/8/8/8/4K3 b - - 0 17";
    let exported = post_json(
        &server,
        "/v1/pgn",
        json!({"fen": black_start, "moves": ["h6", "c7"]}),
    );
    assert_eq!(exported.status, 200);
    let exported_json = exported.json();
    assert_eq!(exported_json["result"], "*");
    assert_eq!(exported_json["startFen"], black_start);
    assert!(exported_json["pgn"].as_str().unwrap().contains(black_start));
    assert!(exported_json["pgn"]
        .as_str()
        .unwrap()
        .contains("17... h6 18. c7 *"));
}

/// Errors have a JSON body, and CORS headers appear only for allowed origins.
#[test]
fn errors_cors_and_not_found_are_json() {
    let server = Server::default();
    let missing = send(&server, "GET", "/v1/nope", None, None);
    assert_eq!(missing.status, 404);
    assert_eq!(error_code(&missing), "not_found");
    assert_eq!(missing.headers["content-type"], "application/json");
    let method = send(
        &server,
        "POST",
        "/v1/health",
        Some("application/json"),
        Some("{}"),
    );
    assert_eq!(method.status, 405);
    assert_eq!(error_code(&method), "method_not_allowed");
    assert!(!send(&server, "GET", "/v1/health", None, None)
        .headers
        .contains_key("access-control-allow-origin"));

    let cors_server = Server::start(Config {
        allowed_origins: AllowedOrigins::parse("https://example.test").unwrap(),
        ..Default::default()
    });
    let no_origin = send(&cors_server, "GET", "/v1/health", None, None);
    assert!(!no_origin
        .headers
        .contains_key("access-control-allow-origin"));
    let origin = send_headers(
        &cors_server,
        "GET",
        "/v1/health",
        None,
        None,
        &[("Origin", "https://example.test")],
    );
    assert_eq!(origin.status, 200);
    assert_eq!(
        origin.headers["access-control-allow-origin"],
        "https://example.test"
    );
    let preflight = send_headers(
        &cors_server,
        "OPTIONS",
        "/v1/analyze",
        None,
        None,
        &[("Origin", "https://example.test")],
    );
    assert_eq!(preflight.status, 204);
    assert_eq!(
        preflight.headers["access-control-allow-origin"],
        "https://example.test"
    );
    assert!(preflight.headers["access-control-allow-methods"].contains("POST"));
}

/// Zero slots and zero time force these two errors without depending on timing.
#[test]
fn search_cap_and_timeout_return_structured_errors() {
    let busy_server = Server::start(Config {
        max_searches: 0,
        ..Default::default()
    });
    let busy = post_json(&busy_server, "/v1/analyze", json!({"depth": 1}));
    assert_eq!(busy.status, 429);
    assert_eq!(error_code(&busy), "busy");

    let timeout_server = Server::start(Config {
        request_timeout_ms: 0,
        ..Default::default()
    });
    let timeout = post_json(
        &timeout_server,
        "/v1/bestmove",
        json!({"fen": "6k1/5ppp/8/8/8/8/5PPP/R5K1 w - - 0 1", "depth": 16, "nodes": 1}),
    );
    assert_eq!(timeout.status, 504);
    assert_eq!(error_code(&timeout), "timeout");
}

/// The limit interrupts a running search, also one that only has a depth and would otherwise
/// run until its node limit.
#[test]
fn timeout_interrupts_a_running_search() {
    let server = Server::start(Config {
        request_timeout_ms: 100,
        ..Default::default()
    });
    let position = "r1bq1rk1/pp2bppp/2n1pn2/2pp4/3P1B2/2PBPN2/PP1N1PPP/R2QK2R w KQ - 0 8";
    let started = std::time::Instant::now();
    let reply = post_json(
        &server,
        "/v1/analyze",
        json!({"fen": position, "depth": 16}),
    );
    let elapsed = started.elapsed();
    assert_eq!(reply.status, 504);
    assert_eq!(error_code(&reply), "timeout");
    assert!(elapsed < Duration::from_millis(600), "took {elapsed:?}");
}

/// Flags are parsed strictly.
#[test]
fn config_flags_and_env_validation() {
    let args = |values: &[&str]| values.iter().map(|v| v.to_string()).collect::<Vec<_>>();
    let config = Config::from_env_and_args(&args(&[
        "--bind",
        "127.0.0.1:9999",
        "--max-searches",
        "4",
        "--cors-origin",
        "*",
        "--request-timeout-ms",
        "5000",
    ]))
    .unwrap();
    assert_eq!(config.bind, "127.0.0.1:9999");
    assert_eq!(config.max_searches, 4);
    assert!(config.allowed_origins.allows_any());
    assert_eq!(config.request_timeout_ms, 5000);
    for bad in [
        vec!["--unknown"],
        vec!["--bind"],
        vec!["--max-searches", "0"],
        vec!["--max-searches", "65"],
        vec!["--request-timeout-ms", "10"],
        vec!["--allowed-origins", "https://example.test/path"],
    ] {
        assert!(Config::from_env_and_args(&args(&bad)).is_err(), "{bad:?}");
    }
}

/// Not a real key.
const KEY: &str = "test-only-key";

/// A server that requires [`KEY`].
fn keyed_server() -> Server {
    Server::start(Config {
        api_key: Some(ApiKey::new(KEY).unwrap()),
        ..Default::default()
    })
}

/// Missing, wrong and misplaced keys are refused on every protected route.
#[test]
fn api_key_protects_every_route_except_health_and_contract() {
    let server = keyed_server();
    let bearer = format!("Bearer {KEY}");
    for (path, method) in EXPECTED_ROUTES {
        let method = method.to_uppercase();
        let is_public = matches!(*path, "/v1/health" | "/v1/openapi.json");
        let body = match *path {
            _ if is_public => None,
            "/v1/move" => Some("{\"move\":\"e4\"}"),
            "/v1/analyze" | "/v1/bestmove" => Some("{\"depth\":1}"),
            _ => Some("{}"),
        };
        let content_type = body.map(|_| "application/json");
        let call = |headers: &[(&str, &str)]| {
            send_headers(&server, &method, path, content_type, body, headers)
        };
        assert_eq!(call(&[("Authorization", &bearer)]).status, 200, "{path}");
        for headers in [
            &[][..],
            &[("Authorization", "Bearer wrong")],
            &[("Authorization", KEY)],
            &[("X-API-Key", KEY)],
        ] {
            let response = call(headers);
            if is_public {
                assert_eq!(response.status, 200, "{path}");
                continue;
            }
            assert_eq!(response.status, 401, "{path} {headers:?}");
            assert_eq!(error_code(&response), "unauthorized");
            assert_eq!(response.headers["content-type"], "application/json");
            assert_eq!(response.headers["www-authenticate"], "Bearer");
            assert!(!response.text().contains(KEY));
        }
    }
    let in_query = format!("/v1/eval?api_key={KEY}");
    assert_eq!(post_json(&server, &in_query, json!({})).status, 401);
    let missing = send(&server, "GET", "/v1/nope", None, None);
    assert_eq!(missing.status, 404);
}

/// Clients may send a key to a server that needs none.
#[test]
fn without_a_key_any_authorization_header_is_ignored() {
    let server = Server::default();
    let response = send_headers(
        &server,
        "POST",
        "/v1/eval",
        Some("application/json"),
        Some("{}"),
        &[("Authorization", "Bearer anything")],
    );
    assert_eq!(response.status, 200);
}

/// Preflights and CORS headers for the default origins.
#[test]
fn default_cors_allows_the_docs_page_and_loopback_only() {
    let server = keyed_server();
    let preflight = |path: &str, origin: &str| {
        send_headers(
            &server,
            "OPTIONS",
            path,
            None,
            None,
            &[
                ("Origin", origin),
                ("Access-Control-Request-Method", "POST"),
                (
                    "Access-Control-Request-Headers",
                    "authorization,content-type",
                ),
            ],
        )
    };
    for origin in [
        "https://epsilonchess.org",
        "http://localhost:8000",
        "http://127.0.0.1:3000",
    ] {
        // Preflights carry no key, and must still succeed.
        let allowed = preflight("/v1/analyze", origin);
        assert_eq!(allowed.status, 204);
        assert!(allowed.body.is_empty());
        assert_eq!(allowed.headers["access-control-allow-origin"], origin);
        let headers = &allowed.headers["access-control-allow-headers"];
        assert!(headers.contains("Authorization") && headers.contains("Content-Type"));
        assert_eq!(allowed.headers["vary"], "Origin");

        // A browser must be able to read the 401 to explain it.
        let rejected = send_headers(
            &server,
            "POST",
            "/v1/eval",
            Some("application/json"),
            Some("{}"),
            &[("Origin", origin)],
        );
        assert_eq!(rejected.status, 401);
        assert_eq!(rejected.headers["access-control-allow-origin"], origin);
        for response in [&allowed, &rejected] {
            assert!(!response
                .headers
                .contains_key("access-control-allow-credentials"));
        }
    }
    for origin in ["https://evil.test", "http://localhost.evil.test", "null"] {
        let denied = preflight("/v1/analyze", origin);
        assert_eq!(denied.status, 401);
        assert!(!denied.headers.contains_key("access-control-allow-origin"));
    }
    assert_eq!(preflight("/v1/nope", "http://localhost:1").status, 404);
    let public = preflight("/v1/health", "https://evil.test");
    assert_eq!(public.status, 405);
}

/// The server refuses to start with settings that would weaken its security.
#[test]
fn unusable_security_settings_stop_the_server() {
    let start = |vars: &[(&str, &str)], args: &[&str]| {
        let output = std::process::Command::new(env!("CARGO_BIN_EXE_epsilon-api"))
            .env_clear()
            .envs(vars.iter().copied())
            // An unusable address makes a valid configuration exit with 1 instead of serving.
            .args(["--bind", "invalid"])
            .args(args)
            .output()
            .unwrap();
        let stderr = String::from_utf8(output.stderr).unwrap();
        assert!(!stderr.contains(KEY), "the key must never be printed");
        (output.status.code(), stderr)
    };
    let any = ["--allowed-origins", "*"];
    assert_eq!(start(&[("EPSILON_API_KEY", KEY)], &[]).0, Some(1));
    assert_eq!(start(&[], &any).0, Some(1));
    for (vars, args) in [
        (&[("EPSILON_API_KEY", "")][..], &[][..]),
        (&[("EPSILON_API_KEY", KEY)], &any),
        (
            &[("EPSILON_API_KEY", KEY), ("EPSILON_API_CORS_ORIGIN", "*")],
            &[],
        ),
        (&[("EPSILON_API_ALLOWED_ORIGINS", "example.test")], &[]),
    ] {
        let (code, stderr) = start(vars, args);
        assert_eq!(code, Some(2), "{stderr}");
    }
}

/// The contract documents the key for every protected route.
#[test]
fn contract_documents_authentication() {
    let spec = load_spec();
    let scheme = &spec["components"]["securitySchemes"]["bearerAuth"];
    assert_eq!(scheme["type"], "http");
    assert_eq!(scheme["scheme"], "bearer");
    for (path, method) in EXPECTED_ROUTES {
        let operation = &spec["paths"][*path][*method];
        if matches!(*path, "/v1/health" | "/v1/openapi.json") {
            assert!(operation["security"].as_array().unwrap().is_empty());
        } else {
            assert!(operation["responses"]["401"].is_object(), "{path}");
        }
    }
}

/// The published copy has to be updated along with the contract.
#[test]
fn website_copy_of_the_contract_is_identical() {
    assert_eq!(
        include_str!("../openapi.json"),
        include_str!("../../public/api-docs/openapi.json"),
        "run python3 scripts/check_openapi.py --write"
    );
}
