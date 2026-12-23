# MCP server

`mcp/` holds `epsilon-chess-mcp`, a [Model Context Protocol](https://modelcontextprotocol.io)
server that lets AI clients use the [REST API v1](api.md): list and validate moves, analyze
positions with the native engine, read the evaluation and export PGN. It runs over stdio,
needs Python 3.10 or later and uses only the standard library. It is not published to PyPI.

## Set up

1. Start the API, as described in [api.md](api.md):

   ```sh
   cargo run --locked --release --manifest-path api/Cargo.toml
   ```

2. Install the server from the repository root, in a virtual environment:

   ```sh
   python3 -m venv ~/.venvs/epsilon-chess-mcp
   ~/.venvs/epsilon-chess-mcp/bin/pip install ./mcp
   ```

3. Add it to a client. Clients often start servers with a minimal `PATH`, so give the
   absolute path of `epsilon-chess-mcp`.

**Claude Code**, and agents that run in it, such as those in Orca:

```sh
claude mcp add epsilon-chess -- ~/.venvs/epsilon-chess-mcp/bin/epsilon-chess-mcp
```

**Claude Desktop** (`claude_desktop_config.json`), and other clients that use the
`mcpServers` format, including a project's `.mcp.json`:

```json
{
  "mcpServers": {
    "epsilon-chess": {
      "command": "/home/me/.venvs/epsilon-chess-mcp/bin/epsilon-chess-mcp",
      "env": { "EPSILON_API_URL": "http://127.0.0.1:8787" }
    }
  }
}
```

**Codex** (`~/.codex/config.toml`):

```toml
[mcp_servers.epsilon-chess]
command = "/home/me/.venvs/epsilon-chess-mcp/bin/epsilon-chess-mcp"
```

To check the installation without a client:

```sh
echo '{"jsonrpc":"2.0","id":1,"method":"ping"}' | epsilon-chess-mcp
# {"jsonrpc":"2.0","id":1,"result":{}}
```

## Environment variables

| Variable | Default | Meaning |
| --- | --- | --- |
| `EPSILON_API_URL` | `http://127.0.0.1:8787` | API root without `/v1`; a proxy path prefix is allowed |
| `EPSILON_API_KEY` | unset | Sent as `Authorization: Bearer ...` when set |
| `EPSILON_API_TIMEOUT` | `40` | Seconds allowed per API call, 1 to 610 |

Empty variables count as unset. An invalid value stops the server at startup with exit
status 2. The key is needed when the API sets its own `EPSILON_API_KEY`, or when a reverse
proxy in front of it requires one. Keep the timeout above the API's search limit (35 s by default), so that the API's own
`timeout` error arrives first.

## Tools

| Tool | Route | Arguments |
| --- | --- | --- |
| `health` | `GET /v1/health` | none |
| `get_openapi` | `GET /v1/openapi.json` | none |
| `get_position` | `POST /v1/position` | `fen`, `moves` |
| `legal_moves` | `POST /v1/legal-moves` | `fen`, `moves` |
| `make_move` | `POST /v1/move` | `fen`, `moves`, `move` (required) |
| `analyze_position` | `POST /v1/analyze` | `fen`, `moves`, `depth` or `movetimeMs`, `nodes`, `elo` |
| `best_move` | `POST /v1/bestmove` | as `analyze_position` |
| `evaluate_position` | `POST /v1/eval` | `fen`, `moves` |
| `export_pgn` | `POST /v1/pgn` | `fen`, `moves` |

Arguments have the names, types and [limits](api.md#limits) of the API's request fields. The
API stores no game, so every call carries the whole position. `make_move` therefore also
serves to validate a move: it changes nothing, and an illegal move returns `illegal_move`.
`best_move` does not apply the move it chooses.

For example, these `tools/call` parameters ask for a mate in one:

```json
{"name": "best_move", "arguments": {"fen": "6k1/5ppp/8/8/8/8/5PPP/R5K1 w - - 0 1", "depth": 3}}
```

The API's JSON reply is returned unchanged in `structuredContent`, and as text in `content`.

## Errors

A failed call returns `isError: true` and the API's error shape, plus the HTTP status if
there was one:

```json
{"error": {"code": "illegal_move", "message": "illegal move \"e5\" at ply 1", "status": 422}}
```

The [API's codes](api.md#endpoints) are passed through. The server adds these:

| Code | Meaning |
| --- | --- |
| `invalid_arguments` | An argument is unknown, missing or outside its limits; nothing was sent |
| `api_unreachable` | No connection to `EPSILON_API_URL` |
| `api_timeout` | No complete reply within `EPSILON_API_TIMEOUT` |
| `unauthorized` | HTTP 401 from the API, or 401 or 403 from a proxy; check `EPSILON_API_KEY` |
| `http_error` | Another HTTP status without an API error body, including any redirect |
| `invalid_response` | The reply is not a JSON object or exceeds 4 MiB |
| `too_many_calls` | Eight calls are already running |

Calls are never retried automatically. Malformed messages, unknown methods and unknown tools
are JSON-RPC errors instead.

## Protocol

Supported versions are `2026-07-28`, which has no handshake and uses `server/discover`, and
`2025-11-25`, `2025-06-18` and `2024-11-05`, which begin with `initialize`. A client that
asks to initialize with another version is offered `2025-11-25`. JSON-RPC batches are not
supported, which is why `2025-03-26` is missing.

Only tools are provided: no resources, prompts, logging or subscriptions. Calls run
concurrently, so replies can arrive out of order. A cancelled call gets no reply, but the API
finishes its search. When the client closes stdin, running calls have 5 seconds to finish.

## Security

- The tools cannot change anything, and are annotated `readOnlyHint: true`. There are no
  file, shell or general network tools: the model chooses among nine fixed routes on the
  configured server, never the address.
- Arguments are checked before anything is sent, and the API checks them again. Each search
  uses CPU on the API host up to the documented limits.
- The key is never written to logs, results or error messages. Set it in the client's `env`
  block or secret store, and do not commit it: `.mcp.json` is usually a shared file.
- Use HTTPS for any API that is not on the same machine. With a key and plain HTTP the
  server logs a warning at startup.
- Redirects are not followed, so the key cannot be forwarded to another host. Proxy
  environment variables apply, except for `localhost` and loopback addresses.
- Stderr holds one startup line and the names of unexpected internal errors. Positions and
  moves are not logged.

## Development

```sh
cd mcp
python -m pip install -e '.[dev]'
python -m pytest
python -m mypy
python -m build
```

The tests start the real server process against a loopback stub, and fail if a tool's schema
differs from `api/openapi.json`. `EPSILON_API_URL` additionally runs `tests/test_live.py`
against a real API, and `tests/test_sdk.py` runs when the official MCP SDK (`mcp`) is
installed. CI is [.github/workflows/mcp.yml](../.github/workflows/mcp.yml).
