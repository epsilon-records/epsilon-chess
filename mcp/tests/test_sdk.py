"""Optional interoperability check: runs when the official MCP SDK (``mcp``) is installed."""

from __future__ import annotations

import asyncio
import sys

import pytest

from conftest import LEGACY, MODERN, Stub, api_error, server_env

# Not plain "mcp", which could match this repository's own mcp/ directory.
sdk = pytest.importorskip("mcp.client.client")
stdio = pytest.importorskip("mcp.client.stdio")


@pytest.mark.parametrize(
    ("mode", "version"),
    [
        ("legacy", LEGACY),
        ("auto", MODERN),
        (MODERN, MODERN),
    ],
)
def test_official_client(stub: Stub, mode: str, version: str) -> None:
    async def run() -> None:
        command = stdio.StdioServerParameters(
            command=sys.executable,
            args=["-m", "epsilon_chess_mcp"],
            env=server_env(EPSILON_API_URL=stub.url),
        )
        async with sdk.Client(command, mode=mode) as client:
            assert client.protocol_version == version
            tools = (await client.list_tools()).tools
            assert len(tools) == 9 and all(t.annotations.read_only_hint for t in tools)
            result = await client.call_tool("best_move", {"moves": ["e4"], "depth": 3})
            assert not result.is_error and result.structured_content == {"ok": True}
            stub.replies.put(api_error(422, "illegal_move", "no"))
            result = await client.call_tool("make_move", {"move": "e5"})
            assert result.is_error
            assert result.structured_content["error"]["code"] == "illegal_move"

    asyncio.run(asyncio.wait_for(run(), 60))
