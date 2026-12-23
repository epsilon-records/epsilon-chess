# Python SDK

`sdk/python/` holds `epsilon-chess`, a typed synchronous client for the
[REST API v1](api.md). It needs Python 3.10 or later and only the standard library. It is
not published to PyPI. From the repository root:

```sh
python -m pip install ./sdk/python
python sdk/python/examples/quickstart.py   # needs a running server, see docs/api.md
```

## Methods

| Method | Route | Returns |
| --- | --- | --- |
| `health()` | `GET /v1/health` | `Health` |
| `openapi()` | `GET /v1/openapi.json` | `dict` |
| `position(fen, moves)` | `POST /v1/position` | `PositionState` |
| `legal_moves(fen, moves)` | `POST /v1/legal-moves` | `LegalMoves` |
| `move(move, fen, moves)` | `POST /v1/move` | `MoveResult` |
| `eval(fen, moves)` | `POST /v1/eval` | `EvalBreakdown` |
| `pgn(fen, moves)` | `POST /v1/pgn` | `Pgn` (export only) |
| `analyze(fen, moves, depth, movetime_ms, nodes, elo)` | `POST /v1/analyze` | `Analysis` |
| `bestmove(...)`, options as `analyze` | `POST /v1/bestmove` | `BestMove` |

Everything except the `move` argument is optional and keyword-only. Without `fen` the game
starts from the standard position. `depth` and `movetime_ms` are mutually exclusive.

Results are frozen dataclasses. JSON `camelCase` fields become `snake_case`, and `from`/`to`
become `from_square`/`to_square`. `to_dict()` returns the API's JSON form. Unknown response
fields are ignored, so additions to v1 do not break the client. `bestmove().state` is the
position that was searched: the chosen move is not applied to it.

## Configuration

```python
Client("http://127.0.0.1:8787", timeout=40.0, max_retries=2, headers=None)
```

- `timeout` covers connecting and each socket read; it is not a total deadline. Keep it above
  the server's search limit (35 s by default) so that the server's own `timeout` error arrives.
- `max_retries` applies to 429, 502, 503 and connection failures, with jittered exponential
  backoff. `Retry-After` in seconds is honoured, up to 8 s. Client timeouts and 504 are not
  retried, because the server may still be searching.
- `headers` are sent with every request.
- Proxy environment variables apply, except for `localhost` and loopback addresses. Redirects
  are reported as `HTTPStatusError`, never followed.
- Calls block. A client can be shared between threads.

## Errors

```text
EpsilonChessError
├── ValidationError (also ValueError)     argument breaks a documented limit; nothing sent
├── TransportError                        no complete response
│   └── RequestTimeoutError (also TimeoutError)
├── ResponseError                         successful response that does not match the contract
└── HTTPStatusError  .status .body .retry_after   non-success reply without an API error body
    └── APIError     .code .message
```

`APIError` has one subclass per documented code: `InvalidRequestError`, `UnauthorizedError`,
`InvalidFenError`, `IllegalMoveError`, `GameOverError`, `PayloadTooLargeError`,
`UnsupportedMediaTypeError`, `NotFoundError`, `MethodNotAllowedError`, `BusyError`, `SearchTimeoutError` and
`InternalServerError`. An unknown code raises plain `APIError`.

## Authentication

If the server sets `EPSILON_API_KEY`, pass the key in `headers`. Use HTTPS except on loopback.

```python
Client(headers={"Authorization": f"Bearer {os.environ['EPSILON_API_KEY']}"})
```

A missing or wrong key raises `UnauthorizedError`.

## Not applicable to this API

- **Pagination:** every response is complete.
- **Idempotency keys:** no call changes server state, so any call can be repeated.
- **Webhooks:** the API sends no events.

## Development

```sh
cd sdk/python
python -m pip install -e '.[dev]'
python -m pytest
python -m mypy
python -m build
```

Tests use a loopback stub whose replies are generated from `api/openapi.yaml`, and fail if a
route, schema, enum or limit there is missing from the client. `EPSILON_API_URL` additionally
runs `tests/test_live.py` against a real server. CI is
[.github/workflows/sdk-python.yml](../.github/workflows/sdk-python.yml).
