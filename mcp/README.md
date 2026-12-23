# epsilon-chess-mcp

MCP stdio server that gives AI clients read-only access to the
[Epsilon Chess REST API v1](https://github.com/epsilon-records/epsilon-chess/blob/main/docs/api.md):
legal moves, move validation, engine analysis, evaluation and PGN export. Python 3.10 or
later, standard library only. Not published to PyPI.

```sh
python -m pip install ./mcp      # from the repository root
epsilon-chess-mcp                # speaks MCP on stdin/stdout; normally started by a client
```

It needs a running `epsilon-api` (default `http://127.0.0.1:8787`). See
[docs/mcp.md](https://github.com/epsilon-records/epsilon-chess/blob/main/docs/mcp.md) for
client configuration, tools, environment variables and security notes.
