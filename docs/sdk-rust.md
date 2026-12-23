# Epsilon Chess Rust SDK

`epsilon-chess-sdk` in [sdk/rust](../sdk/rust) is a typed, blocking client for the
[REST API v1](api.md). It covers every route in [api/openapi.yaml](../api/openapi.yaml).
It is a standalone crate: its dependencies (`serde`, `serde_json`, `ureq`) do not touch
the zero-dependency engine or the API server.

The crate is not published. Use it from Git or a local path:

```toml
[dependencies]
epsilon-chess-sdk = { git = "https://github.com/epsilon-records/epsilon-chess" }
```

Like the engine and API crates, it is licensed GPL-3.0-or-later.

## Quick start

Start the server from the repository root:

```sh
cargo run --locked --manifest-path api/Cargo.toml
```

Then call it:

```rust
use epsilon_chess_sdk::{Client, SearchRequest};

fn main() -> Result<(), epsilon_chess_sdk::Error> {
    let client = Client::new("http://127.0.0.1:8787")?;
    let analysis = client.analyze(&SearchRequest::new().moves(["e4", "e5"]).depth(3))?;
    if let Some(decision) = analysis.decision {
        println!("{}: {}", decision.san, decision.summary);
    }
    Ok(())
}
```

Two examples run against a local server:

```sh
cargo run --manifest-path sdk/rust/Cargo.toml --example analyze -- e4 e5 Nf3
cargo run --manifest-path sdk/rust/Cargo.toml --example self_play
```

## Operations

| Method | Route | Request | Response |
| --- | --- | --- | --- |
| `health` | `GET /v1/health` | none | `HealthResponse` |
| `openapi` | `GET /v1/openapi.json` | none | `serde_json::Value` |
| `position` | `POST /v1/position` | `PositionRequest` | `PositionState` |
| `legal_moves` | `POST /v1/legal-moves` | `PositionRequest` | `LegalMovesResponse` |
| `apply_move` | `POST /v1/move` | `MoveRequest` | `MoveResponse` |
| `evaluate` | `POST /v1/eval` | `PositionRequest` | `EvalBreakdown` |
| `export_pgn` | `POST /v1/pgn` | `PositionRequest` | `PgnResponse` |
| `analyze` | `POST /v1/analyze` | `SearchRequest` | `AnalyzeResponse` |
| `best_move` | `POST /v1/bestmove` | `SearchRequest` | `BestMoveResponse` |

Rust names follow the JSON fields in snake case, with two exceptions: `move` is `mv`, and
the contract's `Result` schema is `GameResult`. `BestMoveResponse::uci()` turns the `0000`
"no legal move" marker into `None`.

`best_move` does not apply the move it chooses: the response's `state` is the searched
position. Use `apply_move`, or add the move to your list, to get the position after it.

The server keeps no game. Store the move list yourself and send it with every call, as the
`self_play` example does.

## Configuration

```rust
use std::time::Duration;
use epsilon_chess_sdk::Client;

let client = Client::builder()
    .base_url("https://chess.example.com/api")
    .timeout(Duration::from_secs(60))
    .connect_timeout(Duration::from_secs(3))
    .header("Authorization", "Bearer ...")
    .build()?;
```

| Setting | Default | Notes |
| --- | --- | --- |
| `base_url` | `http://127.0.0.1:8787` | Server root without `/v1`; a path prefix is allowed |
| `timeout` | 40 s | Whole request. Keep it above the server's search timeout (35 s by default) to receive its `timeout` error |
| `connect_timeout` | 5 s | Opening the connection |
| `header` | none | Sent with every request; values are hidden from `Debug` output |
| `user_agent` | `epsilon-chess-sdk/VERSION` | |
| `env_proxy` | off | Use the standard proxy environment variables |

HTTPS uses the default `rustls` crate feature. Set `default-features = false` for a smaller
build that supports `http://` only. Redirects are never followed.

The client is blocking. Clones share a connection pool and can move between threads. From
async code, call it through a blocking pool such as `tokio::task::spawn_blocking`.

## Errors

| `Error` variant | Meaning |
| --- | --- |
| `Config` | Invalid base URL, header or timeout |
| `Validation` | A field breaks a documented limit; nothing was sent |
| `Transport` | No complete response; `kind` is `Timeout`, `Connect`, `Tls`, `ResponseTooLarge` or `Other` |
| `Api` | Documented error body, with `status`, `code` and `message` |
| `Http` | Another status without that body, usually from a proxy |
| `Decode` | A successful response did not match the contract |

Validation covers sizes, ranges and the exclusive `depth`/`movetimeMs` pair. The server
still decides whether a FEN is valid and a move is legal.

`Error::is_retryable()` is true for `busy`, HTTP 429/502/503 and failed connections. The SDK
does not retry on its own; add a delay before you do.

Unknown response fields are ignored and unknown error codes become `ErrorCode::Other`.
An unknown value in another enum, such as `ResultKind`, is a `Decode` error.

## Authentication

If the server sets `EPSILON_API_KEY`, pass the key with
`.header("Authorization", &format!("Bearer {key}"))`. A missing or wrong key returns an `Api` error
with `ErrorCode::Unauthorized`. Send credentials over HTTPS except on loopback. The same method
works for a reverse proxy that needs credentials.

## Not applicable to this API

The v1 contract defines none of the following, so the SDK does not invent them. A test
fails if the contract gains other security schemes, parameters, callbacks or webhooks.

- **Pagination:** no route returns a collection split into pages. All lists are complete.
- **Idempotency keys:** no route changes server state, so any request is safe to repeat.
- **Webhooks:** the server makes no outbound calls and has no jobs. Searches finish within
  the request.

## Tests

```sh
# Offline: stub server plus checks against the OpenAPI contract
cargo test --locked --manifest-path sdk/rust/Cargo.toml

# End to end, with epsilon-api running locally
EPSILON_API_URL=http://127.0.0.1:8787 \
  cargo test --locked --manifest-path sdk/rust/Cargo.toml --test live -- --ignored
```

The contract tests build samples of every schema, including each enum value and null, and
require a lossless round trip through the Rust types. They read `api/openapi.json`, which
`scripts/check_openapi.py` keeps identical to the YAML. The
[Rust SDK workflow](../.github/workflows/sdk-rust.yml) runs all of the above.
