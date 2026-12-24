//! Client behaviour against a local stub: errors, validation and configuration.

mod common;

use std::error::Error as _;
use std::net::TcpListener;
use std::time::Duration;

use common::Stub;
use epsilon_chess_sdk::*;

/// A valid health response.
const HEALTH: &str =
    r#"{"status":"ok","service":"epsilon-api","version":"1.2.3","apiVersion":"v1"}"#;

/// Builds a client that must be refused, and returns the message.
fn config_error(builder: ClientBuilder) -> String {
    match builder.build() {
        Err(Error::Config(message)) => message,
        other => panic!("expected a configuration error, got {other:?}"),
    }
}

/// Returns the kind of a transport error, after checking that it names its cause.
fn transport_kind(result: Result<HealthResponse, Error>) -> TransportErrorKind {
    match result {
        Err(Error::Transport(error)) => {
            assert!(error.source().is_some());
            error.kind
        }
        other => panic!("expected a transport error, got {other:?}"),
    }
}

/// The API's error body gives its code and message, and only a busy or unavailable server is
/// worth a retry.
#[test]
fn api_errors_are_structured() {
    for (status, code, retryable) in [
        (400, ErrorCode::InvalidFen, false),
        (422, ErrorCode::IllegalMove, false),
        (429, ErrorCode::Busy, true),
        (503, ErrorCode::Other("unavailable".into()), true),
        (504, ErrorCode::Timeout, false),
        (418, ErrorCode::Other("teapot".into()), false),
    ] {
        let body = format!(r#"{{"error":{{"code":"{code}","message":"why"}}}}"#);
        let client = Client::new(Stub::fixed(status, body).url).unwrap();
        let error = client.health().unwrap_err();
        assert_eq!(error.is_retryable(), retryable, "{code}");
        assert_eq!(
            error.to_string(),
            format!("API error {status} ({code}): why")
        );
        let Error::Api(error) = error else {
            panic!("expected an API error, got {error:?}");
        };
        assert_eq!((error.status, error.code), (status, code));
    }
}

/// Other error bodies are cut to 512 characters and kept apart from successful responses with
/// the wrong content.
#[test]
fn other_statuses_and_bad_bodies_are_distinct() {
    let page = "x".repeat(2_000);
    for (status, retryable) in [(302, false), (401, false), (503, true)] {
        let stub = Stub::fixed(status, page.clone());
        let error = Client::new(&stub.url).unwrap().health().unwrap_err();
        assert_eq!(error.is_retryable(), retryable);
        assert!(
            matches!(&error, Error::Http { status: got, body } if *got == status && body.len() == 512),
            "{error:?}"
        );
        assert_eq!(stub.requests().len(), 1, "no redirects or retries");
    }
    for body in ["not json", "{}", r#"{"status":1}"#] {
        let client = Client::new(Stub::fixed(200, body).url).unwrap();
        assert!(matches!(client.health(), Err(Error::Decode(_))), "{body}");
    }
}

/// A newer server may add fields.
#[test]
fn unknown_response_fields_are_ignored() {
    let body = HEALTH.replace('{', r#"{"added":true,"#);
    let health = Client::new(Stub::fixed(200, body).url).unwrap().health();
    assert_eq!(health.unwrap().version, "1.2.3");
}

/// Timeouts, refused connections and oversized bodies are told apart.
#[test]
fn transport_failures_are_classified() {
    // Accepts connections in the backlog but never answers.
    let silent = TcpListener::bind("127.0.0.1:0").unwrap();
    let url = format!("http://{}", silent.local_addr().unwrap());
    let client = Client::builder()
        .base_url(&url)
        .timeout(Duration::from_millis(200));
    let kind = transport_kind(client.build().unwrap().health());
    assert_eq!(kind, TransportErrorKind::Timeout);

    // Nobody listens on the port now, so connecting fails.
    drop(silent);
    let error = Client::new(&url).unwrap().health().unwrap_err();
    assert!(error.is_retryable(), "{error:?}");
    assert_eq!(transport_kind(Err(error)), TransportErrorKind::Connect);

    // One MiB over the cap.
    let large = Stub::fixed(200, " ".repeat(9 * 1024 * 1024));
    let kind = transport_kind(Client::new(&large.url).unwrap().health());
    assert_eq!(kind, TransportErrorKind::ResponseTooLarge);
}

/// Each limit is enforced one step beyond its bound, before any traffic; the bounds themselves
/// are allowed.
#[test]
fn invalid_requests_are_never_sent() {
    let stub = Stub::fixed(500, "");
    let client = Client::new(&stub.url).unwrap();
    let position = PositionRequest::new;
    let search = SearchRequest::new;
    let cases = [
        ("fen", client.position(&position().fen("")).err()),
        (
            "fen",
            client.legal_moves(&position().fen("x".repeat(129))).err(),
        ),
        (
            "moves",
            client.evaluate(&position().moves(vec!["e4"; 257])).err(),
        ),
        (
            "moves",
            client.export_pgn(&position().moves(["e4 e5"])).err(),
        ),
        ("moves", client.position(&position().moves(["\u{7}"])).err()),
        ("move", client.apply_move(&MoveRequest::new("")).err()),
        (
            "move",
            client.apply_move(&MoveRequest::new("x".repeat(17))).err(),
        ),
        ("depth", client.analyze(&search().depth(0)).err()),
        ("depth", client.analyze(&search().depth(17)).err()),
        (
            "depth",
            client.analyze(&search().depth(1).movetime_ms(1)).err(),
        ),
        (
            "movetimeMs",
            client.best_move(&search().movetime_ms(30_001)).err(),
        ),
        ("nodes", client.best_move(&search().nodes(2_000_001)).err()),
        ("elo", client.best_move(&search().elo(999)).err()),
        ("elo", client.best_move(&search().elo(2_401)).err()),
    ];
    for (field, error) in cases {
        match error {
            Some(Error::Validation(error)) => assert_eq!(error.field, field),
            other => panic!("{field}: expected a validation error, got {other:?}"),
        }
    }
    // Not one of them reached the server.
    assert!(stub.requests().is_empty());

    let widest = position()
        .fen("x".repeat(128))
        .moves(vec!["x".repeat(16); 256]);
    assert_eq!(widest.validate(), Ok(()));
    let widest = search().depth(16).nodes(2_000_000).elo(2_400);
    assert_eq!(widest.validate(), Ok(()));
}

/// A path prefix is kept, a repeated header replaces the earlier one, and `Debug` hides
/// secrets.
#[test]
fn headers_and_base_path_are_applied_once() {
    let stub = Stub::fixed(200, HEALTH);
    let client = Client::builder()
        .base_url(format!("{}/chess/", stub.url))
        .header("X-Request-Id", "first")
        .header("x-request-id", "second")
        .header("Authorization", "Bearer secret-token")
        .build()
        .unwrap();
    assert!(!format!("{client:?}").contains("secret-token"));
    client.health().unwrap();

    let request = &stub.requests()[0];
    assert_eq!(request.path, "/chess/v1/health");
    assert_eq!(request.header("x-request-id"), ["second"]);
    assert_eq!(request.header("authorization"), ["Bearer secret-token"]);
    assert_eq!(request.header("accept"), ["application/json"]);
    let agent = concat!("epsilon-chess-sdk/", env!("CARGO_PKG_VERSION"));
    assert_eq!(request.header("user-agent"), [agent]);
}

/// Bad URLs, headers and timeouts are refused, without repeating a secret in the message.
#[test]
fn invalid_configuration_is_rejected() {
    for url in [
        "",
        "localhost:8787",
        "ftp://localhost",
        "http://",
        "http://localhost:",
        "http://localhost:65536",
        "http://[::1]:65536",
        "http://user:hunter2@localhost",
        "http://localhost?key=hunter2",
        "http://localhost/#hunter2",
    ] {
        let message = config_error(Client::builder().base_url(url));
        assert!(!message.contains("hunter2"), "{message}");
    }
    for url in ["http://localhost", "http://[::1]", "http://[::1]:8787"] {
        assert!(Client::new(url).is_ok(), "{url}");
    }
    // HTTPS depends on the optional crate feature.
    let https = Client::new("https://chess.example");
    assert_eq!(https.is_ok(), cfg!(feature = "rustls"));

    for name in ["", "bad name", "under_score", "Content-Type", "HOST"] {
        config_error(Client::builder().header(name, "value"));
    }
    let message = config_error(Client::builder().header("Authorization", "hunter2\r\nX: y"));
    assert!(!message.contains("hunter2"), "{message}");
    config_error(Client::builder().user_agent("a\nb"));
    config_error(Client::builder().timeout(Duration::ZERO));
    config_error(Client::builder().connect_timeout(Duration::ZERO));
}
