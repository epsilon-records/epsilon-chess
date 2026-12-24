# Epsilon Chess REST API (v1)

The repository ships a stateless HTTP/JSON API for the native Epsilon Chess engine.
It is an optional local interface: the zero-dependency engine crate is unchanged in its
dependency policy, and the `api/` crate adds no external crate dependencies beyond the
engine path dependency.

The versioned OpenAPI 3.1 contract is [api/openapi.yaml](../api/openapi.yaml), with the
identical JSON form served at `GET /v1/openapi.json` (and committed as
[api/openapi.json](../api/openapi.json)). Rust, Python and MCP clients should build against
this contract. After editing the YAML, run `python3 scripts/check_openapi.py --write` to update the
JSON form and the website copy. API `v1` is stateless: send a canonical six-field FEN and optional moves
with every request; the server keeps no game history between calls.

Browse the routes and send requests from the [API documentation page](https://epsilonchess.org/api-docs/)
(source: [public/api-docs](../public/api-docs/index.html)). There is no hosted public API yet, so the
page talks to a server you run.

## Run locally

Rust stable is required. From the repository root:

```sh
cargo run --locked --manifest-path api/Cargo.toml
# epsilon-api listening on http://127.0.0.1:8787
```

Or build and run the binary:

```sh
cargo build --locked --release --manifest-path api/Cargo.toml --bin epsilon-api
api/target/release/epsilon-api --bind 127.0.0.1:8787
```

Options (flags take precedence over environment variables):

| Flag | Environment | Default | Meaning |
| --- | --- | --- | --- |
| `--bind ADDR` | `EPSILON_API_BIND` | `127.0.0.1:8787` | Listen address |
| `--max-searches N` | `EPSILON_API_MAX_SEARCHES` | `2` | Concurrent search cap (`1..=64`) |
| `--allowed-origins LIST` | `EPSILON_API_ALLOWED_ORIGINS` | see [Browser access](#browser-access) | Comma-separated browser origins, `*` or `none` |
| `--cors-origin ORIGIN` | `EPSILON_API_CORS_ORIGIN` | | Older name for the same setting |
| | `EPSILON_API_KEY` | unset | Required bearer key, see [Authentication](#authentication) |
| `--request-timeout-ms MS` | `EPSILON_API_REQUEST_TIMEOUT_MS` | `35000` | Hard search timeout (`100..=600000`) |
| `--help`, `--version` | | | Usage or package version |

Bind stays on loopback by default. Only bind a non-loopback interface behind an
authenticated TLS reverse proxy.

## Authentication

Authentication is off unless `EPSILON_API_KEY` is set. When it is set, every route except
`GET /v1/health` and `GET /v1/openapi.json` requires the same key:

```sh
export EPSILON_API_KEY="$(openssl rand -hex 32)"
cargo run --locked --manifest-path api/Cargo.toml

# In another terminal with the same EPSILON_API_KEY:
curl -sS -X POST http://127.0.0.1:8787/v1/eval \
  -H "Authorization: Bearer $EPSILON_API_KEY" \
  -H 'Content-Type: application/json' -d '{}'
```

A missing or wrong key gets 401 with code `unauthorized` and `WWW-Authenticate: Bearer`. The key is
one shared secret of 1–512 printable ASCII characters without spaces. There is no command-line flag
for it, because arguments are visible in process listings. The server never prints it. An empty or
invalid value stops the server instead of leaving it open.

The server itself has no accounts, billing or permissions, so it never returns 402 or 403. A gateway
in front of it may. The documentation page explains both, and shows the gateway's code and message
when it uses the error shape below.

## Browser access

By default, pages on `https://epsilonchess.org`, `http://localhost` and `http://127.0.0.1` (any port)
may call the API. `EPSILON_API_ALLOWED_ORIGINS` replaces that list:

```sh
EPSILON_API_ALLOWED_ORIGINS="https://app.example.com,http://localhost:*"
```

Entries are exact origins. Only the two loopback origins accept `:*` for any port. Use `none` to turn
browser access off. `*` allows every site and is refused together with `EPSILON_API_KEY`.
Preflight requests need no key and allow the `Authorization` and `Content-Type` headers. The server
never sends `Access-Control-Allow-Credentials`, so browsers do not attach cookies.

## Documentation page and your key

The page sends the key only as `Authorization: Bearer <key>` to the base URL you enter. Use a test or
low-privilege key. The key stays in memory by default. You can choose to keep it in the tab's session
storage. It is never put in local storage, a URL or a log, and it is cleared when the base URL
changes. To use the page offline, run `python3 -m http.server -d public 8000` and open
`http://localhost:8000/api-docs/`.

Browsers may ask before letting the public page reach your computer, and some block `http` servers
from an `https` page. The local copy above avoids both.

## Quick examples

```sh
curl -sS http://127.0.0.1:8787/v1/health

curl -sS -X POST http://127.0.0.1:8787/v1/position \
  -H 'Content-Type: application/json' \
  -d '{"moves":["e4","e5","Nf3"]}'

curl -sS -X POST http://127.0.0.1:8787/v1/legal-moves \
  -H 'Content-Type: application/json' -d '{}'

curl -sS -X POST http://127.0.0.1:8787/v1/move \
  -H 'Content-Type: application/json' \
  -d '{"moves":["e4"],"move":"e5"}'

curl -sS -X POST http://127.0.0.1:8787/v1/analyze \
  -H 'Content-Type: application/json' \
  -d '{"fen":"6k1/5ppp/8/8/8/8/5PPP/R5K1 w - - 0 1","depth":3}'

curl -sS -X POST http://127.0.0.1:8787/v1/bestmove \
  -H 'Content-Type: application/json' \
  -d '{"moves":["e4"],"movetimeMs":250}'

curl -sS -X POST http://127.0.0.1:8787/v1/eval \
  -H 'Content-Type: application/json' -d '{}'

curl -sS -X POST http://127.0.0.1:8787/v1/pgn \
  -H 'Content-Type: application/json' \
  -d '{"moves":["f3","e5","g4","Qh4#"]}'

curl -sS http://127.0.0.1:8787/v1/openapi.json
```

## Endpoints

All POST routes require `Content-Type: application/json`, reject unknown fields, and
return `application/json`. Position fields use the same names as `epsilon-engine status
--json`; decision and eval fields match `analyze --json` and `eval --json`.

| Route | Request | Response |
| --- | --- | --- |
| `GET /v1/health` | — | `{status, service, version, apiVersion}` |
| `GET /v1/openapi.json` | — | OpenAPI 3.1 document |
| `POST /v1/position` | `PositionRequest` | Full engine state (`PositionState`) |
| `POST /v1/legal-moves` | `PositionRequest` | `{fen, side, inCheck, result, legal, drawClaims}` |
| `POST /v1/move` | `PositionRequest` + `move` | `{move, state}` |
| `POST /v1/analyze` | `SearchRequest` | `{state, decision}` (decision is `null` when the game is over) |
| `POST /v1/bestmove` | `SearchRequest` | `{bestmove, san, state}`; `0000` when finished; `state` is the searched position before the move is applied |
| `POST /v1/eval` | `PositionRequest` | Classical evaluation breakdown |
| `POST /v1/pgn` | `PositionRequest` | `{pgn, result, startFen}` (PGN export only) |

`PositionRequest` has optional `fen` (defaults to the standard start position) and optional
`moves` (array of SAN or UCI tokens replayed in order). `SearchRequest` adds optional
`depth`, `movetimeMs`, `nodes` and `elo`. `depth` and `movetimeMs` are mutually exclusive.
Moves may be SAN such as `Nf3`, `O-O`, `exd8=Q+` or UCI such as `g1f3`, `e7e8q`; check and
mate markers are optional.

`POST /v1/bestmove` does not apply the chosen move. Its `state` is the state of the position
that was searched (the same state `POST /v1/position` returns for the same `fen` and `moves`);
`bestmove` and `san` identify the chosen move separately. Call `POST /v1/move` to apply it.

Errors use one shape:

```json
{"error":{"code":"illegal_move","message":"illegal move \"e5\" at ply 1"}}
```

Codes: `invalid_request` (400), `unauthorized` (401), `invalid_fen` (400), `illegal_move` (422), `game_over` (422),
`payload_too_large` (413), `unsupported_media_type` (415), `busy` (429), `timeout` (504),
`not_found` (404), `method_not_allowed` (405), `internal_error` (500).

## Limits

| Limit | Value |
| --- | --- |
| Request body | 32,768 bytes |
| FEN length | 128 bytes, canonical six-field FEN validated for position consistency |
| Moves per request | 256 tokens, each 1–16 bytes, no whitespace or control characters |
| Move token | SAN or UCI resolved against legal moves |
| Search depth | 1–16 plies |
| Search movetime | 1–30,000 ms |
| Search nodes | 1–2,000,000 (server ceiling; default cap 2,000,000) |
| Approximate Elo cap | 1,000–2,400 (uncalibrated) |
| Concurrent searches | 2 by default (configurable 1–64); excess requests get 429 `busy` |
| Search timeout | 35 s by default; interrupts the search and returns 504 `timeout` |
| Sending a request, reading a reply | 15 s in all for each; then the connection is closed |
| Open connections | 64; excess connections get 429 `busy` |
| PGN output | bounded by the 256-move request cap and 65,536-byte schema cap |

`analyze` and `bestmove` default to at most 8 plies, 1,500 ms and no opening book, matching
the CLI analysis path. Supplying `depth` searches to at most that depth within the node cap;
supplying `movetimeMs` searches up to 64 plies within the time and node caps. Searches run
on a blocking pool behind a semaphore so the HTTP runtime stays responsive.

## Security and deployment

- Local default (`127.0.0.1:8787`) has no authentication by design. Do not expose it directly
  to an untrusted network, even with `EPSILON_API_KEY`: the server speaks plain HTTP.
- For any public or shared deployment, place the process behind a TLS-terminating reverse
  proxy, require authentication/authorization, add request rate limits and network policy,
  and keep the bind address on a private interface. Set `EPSILON_API_ALLOWED_ORIGINS` to the exact
  origins that need browser access, or `none`.
- The server exposes no filesystem, shell, arbitrary engine path or outbound network access.
  Every request is parsed into the fixed engine types and all sizes/depths/times/nodes are
  bounded. Request bodies and search concurrency are capped; excess search requests return
  `429` instead of queueing without bound.
- Run as an unprivileged user/container with CPU and memory limits. One heavy build at a time
  on the 2 GB agent host; CI uses hosted Linux runners for API tests and does not build macOS.

This repository does not deploy or publish the API service; release workflow rules remain
unchanged.
