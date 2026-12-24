//! Checks the SDK's types, limits and routes against the committed OpenAPI contract.

mod common;

use std::collections::BTreeSet;

use common::{samples, schema, spec, Stub};
use epsilon_chess_sdk::*;
use serde::de::DeserializeOwned;
use serde::Serialize;
use serde_json::{json, Value};

/// Every schema sample must survive typed decoding and encoding unchanged.
fn round_trip<T: DeserializeOwned + Serialize>(spec: &Value, name: &str) {
    for sample in samples(spec, &schema(name)) {
        let typed: T = serde_json::from_value(sample.clone())
            .unwrap_or_else(|error| panic!("{name}: {error}\n{sample}"));
        assert_eq!(serde_json::to_value(typed).unwrap(), sample, "{name}");
    }
}

/// The table covers every schema in the contract, so a new one fails here until the SDK
/// supports it.
#[test]
fn types_match_every_contract_schema() {
    let spec = spec();
    let mut covered = BTreeSet::new();
    macro_rules! check {
        ($($name:literal => $type:ty,)*) => {
            $(round_trip::<$type>(&spec, $name); covered.insert($name);)*
        };
    }
    check! {
        "HealthResponse" => HealthResponse,
        "PositionRequest" => PositionRequest,
        "MoveRequest" => MoveRequest,
        "SearchRequest" => SearchRequest,
        "Move" => Move,
        "Result" => GameResult,
        "Piece" => Option<Piece>,
        "DrawClaim" => DrawClaim,
        "HistoryItem" => HistoryItem,
        "Opening" => Opening,
        "Reading" => Reading,
        "NullableResult" => Option<GameResult>,
        "NullableReading" => Option<Reading>,
        "NullableOpening" => Option<Opening>,
        "NullableDecision" => Option<Decision>,
        "PositionState" => PositionState,
        "LegalMovesResponse" => LegalMovesResponse,
        "MoveResponse" => MoveResponse,
        "StepNote" => StepNote,
        "Decision" => Decision,
        "AnalyzeResponse" => AnalyzeResponse,
        "BestMoveResponse" => BestMoveResponse,
        "PgnResponse" => PgnResponse,
        "ScorePair" => ScorePair,
        "EvalTerms" => EvalTerms,
        "EvalBreakdown" => EvalBreakdown,
        "MoveToken" => String,
    }
    // Checked by the error tests instead.
    covered.insert("ErrorResponse");
    let schemas = spec["components"]["schemas"].as_object().unwrap();
    let schemas: BTreeSet<&str> = schemas.keys().map(String::as_str).collect();
    assert_eq!(covered, schemas);
}

/// Every operation in the contract has a client method that uses the right method, path and
/// body.
#[test]
fn client_covers_every_operation() {
    let spec = spec();
    let mut expected = BTreeSet::new();
    // For each path, a valid response made from its schema.
    let mut replies = Vec::new();
    for (path, methods) in spec["paths"].as_object().unwrap() {
        for (method, operation) in methods.as_object().unwrap() {
            let schema = &operation["responses"]["200"]["content"]["application/json"]["schema"];
            expected.insert((method.to_uppercase(), path.clone()));
            replies.push((path.clone(), samples(&spec, schema)[0].to_string()));
        }
    }
    let stub = Stub::new(move |request| {
        let (_, reply) = replies
            .iter()
            .find(|(path, _)| *path == request.path)
            .unwrap();
        (200, reply.clone())
    });
    let client = Client::new(&stub.url).unwrap();
    let position = PositionRequest::new().moves(["e4"]);
    let search = SearchRequest::from(position.clone()).depth(2);

    client.health().unwrap();
    client.openapi().unwrap();
    client.position(&position).unwrap();
    client.legal_moves(&position).unwrap();
    client
        .apply_move(&MoveRequest::new("e5").moves(["e4"]))
        .unwrap();
    client.evaluate(&position).unwrap();
    client.export_pgn(&position).unwrap();
    client.analyze(&search).unwrap();
    client.best_move(&search).unwrap();

    let requests = stub.requests();
    let called: BTreeSet<_> = requests
        .iter()
        .map(|request| (request.method.clone(), request.path.clone()))
        .collect();
    assert_eq!(called, expected);
    for request in requests.iter().filter(|request| request.method == "POST") {
        assert_eq!(request.header("content-type"), ["application/json"]);
        // Exactly one length and no chunked encoding, as the server requires.
        assert_eq!(request.header("content-length").len(), 1);
        assert!(request.header("transfer-encoding").is_empty());
        let body: Value = serde_json::from_slice(&request.body).unwrap();
        let expected = match request.path.as_str() {
            "/v1/move" => json!({"moves": ["e4"], "move": "e5"}),
            "/v1/analyze" | "/v1/bestmove" => json!({"moves": ["e4"], "depth": 2}),
            _ => json!({"moves": ["e4"]}),
        };
        assert_eq!(body, expected);
    }
}

/// Every documented code has its own variant, and the constants equal the contract's bounds.
#[test]
fn error_codes_and_limits_match_the_contract() {
    let spec = spec();
    let schemas = &spec["components"]["schemas"];
    let codes = &schemas["ErrorResponse"]["properties"]["error"]["properties"]["code"]["enum"];
    for code in codes.as_array().unwrap() {
        let parsed = ErrorCode::from(code.as_str().unwrap().to_string());
        assert!(!matches!(parsed, ErrorCode::Other(_)), "{code}");
        assert_eq!(parsed.as_str(), code);
    }

    let search = &schemas["SearchRequest"]["properties"];
    assert_eq!(search["fen"]["maxLength"], limits::MAX_FEN_BYTES);
    assert_eq!(search["moves"]["maxItems"], limits::MAX_MOVES);
    assert_eq!(schemas["MoveToken"]["maxLength"], limits::MAX_MOVE_BYTES);
    assert_eq!(search["depth"]["maximum"], limits::MAX_DEPTH);
    assert_eq!(search["movetimeMs"]["maximum"], limits::MAX_MOVETIME_MS);
    assert_eq!(search["nodes"]["maximum"], limits::MAX_NODES);
    assert_eq!(search["elo"]["minimum"], limits::MIN_ELO);
    assert_eq!(search["elo"]["maximum"], limits::MAX_ELO);
    assert_eq!(spec["servers"][0]["url"], DEFAULT_BASE_URL);
}

/// The contract has no feature that the SDK would silently miss.
#[test]
fn contract_still_has_no_cross_cutting_features() {
    // docs/sdk-rust.md says these do not apply. Revisit the SDK if the contract adds them.
    let spec = spec();
    assert!(spec.get("webhooks").is_none());
    // An optional bearer key is the only authentication; callers send it with `header`.
    assert_eq!(spec["security"], json!([{}, {"bearerAuth": []}]));
    let schemes = spec["components"]["securitySchemes"].as_object().unwrap();
    assert_eq!(schemes.len(), 1);
    assert_eq!(schemes["bearerAuth"]["type"], "http");
    assert_eq!(schemes["bearerAuth"]["scheme"], "bearer");
    for path in spec["paths"].as_object().unwrap().values() {
        for operation in path.as_object().unwrap().values() {
            for key in ["parameters", "callbacks"] {
                assert!(operation.get(key).is_none(), "{key}");
            }
            // Public routes opt out; no route asks for anything stricter.
            assert!(operation
                .get("security")
                .is_none_or(|own| *own == json!([])));
        }
    }
}
