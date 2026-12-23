"""Command-line entry point: ``epsilon-chess-mcp`` or ``python -m epsilon_chess_mcp``."""

from __future__ import annotations

import os
import sys

from . import __version__
from .api import Api, ConfigError
from .server import Server

USAGE = """Usage: epsilon-chess-mcp [--help | --version]

MCP server for the Epsilon Chess REST API. Reads JSON-RPC messages from stdin and
writes them to stdout, one per line. An MCP client normally starts it.

Environment:
  EPSILON_API_URL      API root without /v1 (default: http://127.0.0.1:8787)
  EPSILON_API_KEY      Sent as "Authorization: Bearer ..." when set
  EPSILON_API_TIMEOUT  Seconds allowed per API call, 1..610 (default: 40)"""


def main() -> int:
    args = sys.argv[1:]
    if args in (["--help"], ["-h"]):
        print(USAGE)
        return 0
    if args == ["--version"]:
        print(__version__)
        return 0
    if args:
        print(USAGE, file=sys.stderr)
        return 2
    try:
        api = Api.from_env(os.environ)
    except ConfigError as error:
        print(f"epsilon-chess-mcp: {error}", file=sys.stderr)
        return 2
    print(
        f"epsilon-chess-mcp {__version__}: using {api.describe()}",
        file=sys.stderr,
        flush=True,
    )
    try:
        Server(api, sys.stdin.buffer, sys.stdout.buffer).run()
    except KeyboardInterrupt:
        return 130
    return 0


if __name__ == "__main__":
    sys.exit(main())
