//! End-to-end checks against a real local `epsilon-api`. Run them with:
//! `EPSILON_API_URL=http://127.0.0.1:8787 cargo test --test live -- --ignored`

use std::io::{Read, Write};
use std::net::TcpStream;

use epsilon_chess_sdk::*;
use serde::Serialize;
use serde_json::Value;

/// White mates with Ra8, since Black's own pawns block the king's escape.
const BACK_RANK: &str = "6k1/5ppp/8/8/8/8/5PPP/R5K1 w - - 0 1";

/// The server to test, from the environment.
fn url() -> String {
    std::env::var("EPSILON_API_URL").expect("set EPSILON_API_URL")
}

/// Send the same body without the SDK, so typed models cannot hide a dropped field.
fn raw(path: &str, body: &impl Serialize) -> Value {
    let url = url();
    let address = url.strip_prefix("http://").unwrap();
    let body = serde_json::to_string(body).unwrap();
    let mut stream = TcpStream::connect(address).unwrap();
    write!(
        stream,
        "POST {path} HTTP/1.1\r\nHost: {address}\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{body}",
        body.len()
    )
    .unwrap();
    // The server closes the connection after its response, so read to the end.
    let mut response = String::new();
    stream.read_to_string(&mut response).unwrap();
    serde_json::from_str(response.split_once("\r\n\r\n").unwrap().1).unwrap()
}

/// Asserts that a typed response, turned back into JSON, equals the raw one.
fn same(typed: &impl Serialize, path: &str, body: &impl Serialize) {
    assert_eq!(
        serde_json::to_value(typed).unwrap(),
        raw(path, body),
        "{path}"
    );
}

/// Each operation decodes the real responses without losing a field, including a finished game.
#[test]
#[ignore = "needs a running epsilon-api"]
fn typed_responses_match_the_real_server() {
    let client = Client::new(url()).unwrap();
    assert_eq!(client.health().unwrap().api_version, "v1");
    assert_eq!(client.openapi().unwrap()["openapi"], "3.1.0");

    // Fool's mate, the shortest possible game.
    let mate = PositionRequest::new().moves(["f3", "e5", "g4", "Qh4#"]);
    for request in [
        PositionRequest::new(),
        PositionRequest::new().moves(["e4", "c5", "Nf3"]),
        PositionRequest::new().fen(BACK_RANK),
        mate.clone(),
    ] {
        same(
            &client.position(&request).unwrap(),
            "/v1/position",
            &request,
        );
        same(
            &client.legal_moves(&request).unwrap(),
            "/v1/legal-moves",
            &request,
        );
        same(&client.evaluate(&request).unwrap(), "/v1/eval", &request);
        same(&client.export_pgn(&request).unwrap(), "/v1/pgn", &request);
    }
    let request = MoveRequest::new("e5").moves(["e4"]);
    let applied = client.apply_move(&request).unwrap();
    assert_eq!(applied.mv.uci, "e7e5");
    same(&applied, "/v1/move", &request);

    let request = SearchRequest::new().fen(BACK_RANK).depth(3);
    let analysis = client.analyze(&request).unwrap();
    assert_eq!(analysis.decision.as_ref().unwrap().uci, "a1a8");
    same(&analysis, "/v1/analyze", &request);
    let best = client.best_move(&request).unwrap();
    assert_eq!(best.uci(), Some("a1a8"));
    let searched = client.position(&PositionRequest::new().fen(BACK_RANK));
    assert_eq!(best.state, searched.unwrap(), "the move is not applied");
    same(&best, "/v1/bestmove", &request);

    let finished = SearchRequest::from(mate.clone()).depth(1);
    assert!(client.analyze(&finished).unwrap().decision.is_none());
    assert_eq!(client.best_move(&finished).unwrap().uci(), None);
    assert_eq!(
        client.export_pgn(&mate).unwrap().result,
        PgnResult::BlackWins
    );
}

/// Real refusals arrive as [`Error::Api`] with the documented status and code.
#[test]
#[ignore = "needs a running epsilon-api"]
fn real_server_errors_are_structured() {
    let client = Client::new(url()).unwrap();
    let mate = ["f3", "e5", "g4", "Qh4#"];
    for (error, status, code) in [
        (
            client
                .position(&PositionRequest::new().fen("nonsense"))
                .err(),
            400,
            ErrorCode::InvalidFen,
        ),
        (
            client.apply_move(&MoveRequest::new("Ke4")).err(),
            422,
            ErrorCode::IllegalMove,
        ),
        (
            client.apply_move(&MoveRequest::new("a3").moves(mate)).err(),
            422,
            ErrorCode::GameOver,
        ),
    ] {
        match error {
            Some(Error::Api(error)) => assert_eq!((error.status, error.code), (status, code)),
            other => panic!("expected {code}, got {other:?}"),
        }
    }
}
