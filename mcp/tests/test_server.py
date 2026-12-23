"""Drives the real server process against a stub API."""

from __future__ import annotations

from collections.abc import Callable
import json
import subprocess
import sys
import threading
from typing import Any

import pytest

from conftest import MODERN, Mcp, Reply, Stub, api_error, modern_meta, server_env

KEY = "s3cret-Token.value"
Spawn = Callable[..., Mcp]


# Protocol: handshake clients (2025-11-25 and earlier)


@pytest.mark.parametrize(
    ("asked", "answered"),
    [
        ("2025-11-25", "2025-11-25"),
        ("2025-06-18", "2025-06-18"),
        ("2024-11-05", "2024-11-05"),
        ("2025-03-26", "2025-11-25"),
        ("1999-01-01", "2025-11-25"),
    ],
)
def test_initialize(stub: Stub, spawn: Spawn, asked: str, answered: str) -> None:
    result = spawn(EPSILON_API_URL=stub.url).initialize(asked)
    assert result["protocolVersion"] == answered
    assert result["capabilities"] == {"tools": {}}
    assert result["serverInfo"]["name"] == "epsilon-chess"
    assert stub.requests.empty()


def test_requests_before_initialize(stub: Stub, spawn: Spawn) -> None:
    mcp = spawn(EPSILON_API_URL=stub.url)
    assert mcp.request("ping")["result"] == {}
    assert mcp.request("tools/list")["error"]["code"] == -32602
    assert mcp.request("tools/call", {"name": "health"})["error"]["code"] == -32602
    assert mcp.request("initialize", {})["error"]["code"] == -32602
    assert stub.requests.empty()


def test_tools_list(mcp: Mcp) -> None:
    result = mcp.request("tools/list")["result"]
    assert set(result) == {"tools"}
    tools = {tool["name"]: tool for tool in result["tools"]}
    assert list(tools) == [
        "health",
        "get_openapi",
        "get_position",
        "legal_moves",
        "make_move",
        "analyze_position",
        "best_move",
        "evaluate_position",
        "export_pgn",
    ]
    for tool in tools.values():
        assert tool["description"] and tool["title"]
        assert tool["inputSchema"]["type"] == "object"
        assert tool["inputSchema"]["additionalProperties"] is False
        hints = {k: v for k, v in tool["annotations"].items() if k != "title"}
        assert hints == {
            "readOnlyHint": True,
            "destructiveHint": False,
            "idempotentHint": True,
            "openWorldHint": False,
        }
    assert tools["make_move"]["inputSchema"]["required"] == ["move"]
    assert mcp.request("tools/list", {"cursor": "x"})["error"]["code"] == -32602


# Protocol: stateless clients (2026-07-28)


def test_stateless_requests(stub: Stub, spawn: Spawn) -> None:
    mcp = spawn(EPSILON_API_URL=stub.url)
    params: dict[str, Any] = {"_meta": modern_meta()}
    found = mcp.request("server/discover", params)["result"]
    assert found["supportedVersions"] == [MODERN] and found["capabilities"] == {
        "tools": {}
    }
    listed = mcp.request("tools/list", params)["result"]
    called = mcp.request("tools/call", {**params, "name": "health"})["result"]
    rejected = mcp.request(
        "tools/call", {**params, "name": "best_move", "arguments": {"depth": 99}}
    )["result"]
    assert len(listed["tools"]) == 9 and not called["isError"] and rejected["isError"]
    for result in (found, listed, called, rejected):
        assert result["resultType"] == "complete"
        assert (
            result["_meta"]["io.modelcontextprotocol/serverInfo"]["name"]
            == "epsilon-chess"
        )
    for result in (found, listed):
        assert result["ttlMs"] >= 0 and result["cacheScope"] == "public"
    assert (
        mcp.request("ping", params)["error"]["code"] == -32601
    )  # Removed in this version.


def test_stateless_metadata_errors(stub: Stub, spawn: Spawn) -> None:
    mcp = spawn(EPSILON_API_URL=stub.url)
    error = mcp.request("tools/list", {"_meta": modern_meta("1900-01-01")})["error"]
    assert error["code"] == -32022
    assert error["data"] == {"supported": [MODERN], "requested": "1900-01-01"}
    meta = modern_meta()
    del meta["io.modelcontextprotocol/clientCapabilities"]
    assert mcp.request("tools/list", {"_meta": meta})["error"]["code"] == -32602
    assert mcp.request("server/discover")["error"]["code"] == -32602


# Protocol: malformed input


def test_malformed_messages_do_not_stop_the_server(mcp: Mcp) -> None:
    for raw, code, request_id in [
        (b"{nope\n", -32700, None),
        (b"\xff\xfe\n", -32700, None),
        (b"[" * 100_000 + b"\n", -32700, None),
        (b"x" * (3 * 1024 * 1024) + b"\n", -32600, None),
        (b"[]\n", -32600, None),
        (b"3\n", -32600, None),
        (b'{"jsonrpc":"2.0"}\n', -32600, None),
        (b'{"id":7,"method":"ping"}\n', -32600, 7),
        (b'{"jsonrpc":"2.0","id":null,"method":"ping"}\n', -32600, None),
        (b'{"jsonrpc":"2.0","id":true,"method":"ping"}\n', -32600, None),
        (b'{"jsonrpc":"2.0","id":"a","method":5}\n', -32600, "a"),
        (b'{"jsonrpc":"2.0","id":"a","method":"ping","params":[]}\n', -32602, "a"),
        (b'{"jsonrpc":"2.0","id":"a","method":"resources/list"}\n', -32601, "a"),
    ]:
        mcp.send_raw(raw)
        reply = mcp.receive()
        assert (reply["error"]["code"], reply["id"]) == (code, request_id), raw[:60]
    # Blank lines, notifications and stray responses get no reply.
    mcp.send_raw(b"\n\r\n")
    mcp.send({"jsonrpc": "2.0", "method": "notifications/whatever", "params": 3})
    mcp.send(
        {
            "jsonrpc": "2.0",
            "method": "notifications/cancelled",
            "params": {"requestId": []},
        }
    )
    mcp.send({"jsonrpc": "2.0", "id": 1, "result": {}})
    assert mcp.request("ping")["result"] == {}


@pytest.mark.parametrize(
    "params",
    [
        {},
        {"name": "shell"},
        {"name": ["health"]},
        {"name": "health", "arguments": []},
    ],
)
def test_bad_tool_calls_are_protocol_errors(mcp: Mcp, params: Any) -> None:
    assert mcp.request("tools/call", params)["error"]["code"] == -32602


# Tool calls

POSITION = {"fen": "8/8/8/8/8/8/8/K1k5 w - - 0 1", "moves": ["Ka2", "c1c2"]}
SEARCH = {**POSITION, "depth": 16, "nodes": 2_000_000, "elo": 2400}


@pytest.mark.parametrize(
    ("name", "path", "arguments"),
    [
        ("health", "/v1/health", None),
        ("get_openapi", "/v1/openapi.json", None),
        ("get_position", "/v1/position", POSITION),
        ("legal_moves", "/v1/legal-moves", {}),
        ("make_move", "/v1/move", {**POSITION, "move": "Ka1"}),
        ("analyze_position", "/v1/analyze", SEARCH),
        ("best_move", "/v1/bestmove", {"movetimeMs": 30_000, "elo": 1000}),
        ("evaluate_position", "/v1/eval", {"moves": ["e4"] * 256}),
        ("export_pgn", "/v1/pgn", POSITION),
    ],
)
def test_calls_reach_their_route(
    stub: Stub, mcp: Mcp, name: str, path: str, arguments: dict[str, Any] | None
) -> None:
    value = {"text": "é ♞\n\u2028", "none": None}
    stub.replies.put(Reply(body=json.dumps(value).encode()))
    result = mcp.call(name, **(arguments or {}))
    assert result["isError"] is False and result["structuredContent"] == value
    assert json.loads(result["content"][0]["text"]) == value
    request = stub.requests.get_nowait()
    assert (request.method, request.path) == (
        "GET" if arguments is None else "POST",
        path,
    )
    assert request.body == arguments
    assert "authorization" not in request.headers
    if arguments is not None:
        assert request.headers["content-type"] == "application/json"


@pytest.mark.parametrize(
    ("name", "arguments", "message"),
    [
        ("health", {"x": 1}, "unknown argument 'x'"),
        ("get_position", {"path": "/etc/passwd"}, "unknown argument 'path'"),
        ("get_position", {"depth": 1}, "unknown argument 'depth'"),
        ("get_position", {"fen": None}, "fen must be a string"),
        ("get_position", {"fen": ""}, "fen must be 1..128 bytes"),
        ("get_position", {"fen": "x" * 129}, "fen must be 1..128 bytes"),
        ("get_position", {"moves": "e4"}, "moves must be an array"),
        ("get_position", {"moves": ["e4"] * 257}, "more than 256"),
        ("get_position", {"moves": ["e4", 5]}, "moves[1] must be a string"),
        ("get_position", {"moves": ["e4\n"]}, "whitespace"),
        ("get_position", {"moves": ["♞" * 6]}, "1..16 bytes"),
        ("make_move", {}, "move is required"),
        ("make_move", {"move": "e4 e5"}, "whitespace"),
        ("best_move", {"depth": 0}, "1..16"),
        ("best_move", {"depth": 17}, "1..16"),
        ("best_move", {"depth": True}, "integer"),
        ("best_move", {"depth": "3"}, "integer"),
        ("best_move", {"depth": 2.5}, "integer"),
        ("best_move", {"depth": float("inf")}, "integer"),
        ("best_move", {"movetimeMs": 30_001}, "1..30000"),
        ("best_move", {"nodes": 2_000_001}, "1..2000000"),
        ("analyze_position", {"elo": 999}, "1000..2400"),
        ("analyze_position", {"depth": 3, "movetimeMs": 100}, "not both"),
    ],
)
def test_invalid_arguments_are_not_sent(
    stub: Stub, mcp: Mcp, name: str, arguments: dict[str, Any], message: str
) -> None:
    error = mcp.error(name, **arguments)
    assert error["code"] == "invalid_arguments" and message in error["message"]
    assert stub.requests.empty()


def test_whole_floats_are_integers(stub: Stub, mcp: Mcp) -> None:
    assert not mcp.call("best_move", depth=3.0)["isError"]
    assert stub.requests.get_nowait().body == {"depth": 3}


# API failures


@pytest.mark.parametrize(
    ("status", "code"),
    [
        (400, "invalid_fen"),
        (422, "illegal_move"),
        (429, "busy"),
        (500, "internal_error"),
        (504, "timeout"),
    ],
)
def test_api_errors_keep_their_code(
    stub: Stub, mcp: Mcp, status: int, code: str
) -> None:
    stub.replies.put(api_error(status, code, "why"))
    assert mcp.error("get_position") == {
        "code": code,
        "message": "why",
        "status": status,
    }


@pytest.mark.parametrize(
    ("reply", "code"),
    [
        (Reply(401, b"<html>login</html>"), "unauthorized"),
        (Reply(403, b"{}"), "unauthorized"),
        (Reply(502, b"upstream detail"), "http_error"),
        (Reply(500, b'{"error":{"code":1,"message":2}}'), "http_error"),
        (Reply(302, b"", {"Location": "/v1/health"}), "http_error"),
        (Reply(body=b"<html>"), "invalid_response"),
        (Reply(body=b"[1]"), "invalid_response"),
        (Reply(body=b""), "invalid_response"),
        (Reply(body=b"[" * 100_000), "invalid_response"),
        (Reply(body=b" " * (4 * 1024 * 1024 + 1)), "invalid_response"),
    ],
)
def test_unexpected_replies(stub: Stub, mcp: Mcp, reply: Reply, code: str) -> None:
    stub.replies.put(reply)
    error = mcp.error("health")
    assert error["code"] == code
    assert "login" not in error["message"] and "upstream" not in error["message"]
    assert stub.requests.qsize() == 1  # Redirects are not followed.
    assert not mcp.call("health")["isError"]


def test_unreachable_api(spawn: Spawn) -> None:
    unused = Stub()
    unused.close()
    mcp = spawn(EPSILON_API_URL=unused.url)
    mcp.initialize()
    error = mcp.error("health")
    assert error["code"] == "api_unreachable" and unused.url in error["message"]


def test_timeout(stub: Stub, spawn: Spawn) -> None:
    stub.replies.put(Reply(gate=stub.gate))
    mcp = spawn(EPSILON_API_URL=stub.url, EPSILON_API_TIMEOUT="1")
    mcp.initialize()
    assert mcp.error("best_move")["code"] == "api_timeout"


# Concurrency, cancellation and shutdown


def test_ping_during_a_call_and_cancellation(stub: Stub, mcp: Mcp) -> None:
    stub.replies.put(Reply(gate=stub.gate))
    call_id = mcp.start("tools/call", {"name": "best_move"})
    stub.requests.get(timeout=10)
    assert mcp.request("ping")["result"] == {}
    mcp.send(
        {
            "jsonrpc": "2.0",
            "id": call_id,
            "method": "tools/call",
            "params": {"name": "health"},
        }
    )
    duplicate = mcp.receive()
    assert duplicate["id"] == call_id and duplicate["error"]["code"] == -32600
    mcp.send(
        {
            "jsonrpc": "2.0",
            "method": "notifications/cancelled",
            "params": {"requestId": call_id},
        }
    )
    assert mcp.request("ping")["result"] == {}  # The cancellation has been read.
    stub.gate.set()
    assert mcp.call("health")["isError"] is False
    assert mcp.close() == 0
    assert mcp.messages.empty()  # No reply was sent for the cancelled call.


def test_concurrent_calls_are_limited(stub: Stub, mcp: Mcp) -> None:
    for _ in range(8):
        stub.replies.put(Reply(gate=stub.gate))
    ids = {mcp.start("tools/call", {"name": "best_move"}) for _ in range(8)}
    assert mcp.error("health")["code"] == "too_many_calls"
    stub.gate.set()
    assert {mcp.receive()["id"] for _ in ids} == ids


def test_running_calls_finish_after_end_of_input(stub: Stub, mcp: Mcp) -> None:
    stub.replies.put(Reply(gate=stub.gate))
    call_id = mcp.start("tools/call", {"name": "best_move"})
    stub.requests.get(timeout=10)
    threading.Timer(0.3, stub.gate.set).start()
    assert mcp.close() == 0
    assert mcp.receive()["id"] == call_id


def test_client_that_disappears(stub: Stub) -> None:
    with subprocess.Popen(
        [sys.executable, "-m", "epsilon_chess_mcp"],
        env=server_env(EPSILON_API_URL=stub.url),
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    ) as process:
        assert process.stdin and process.stdout and process.stderr
        process.stdout.close()
        process.stdin.write(b'{"jsonrpc":"2.0","id":1,"method":"ping"}\n')
        process.stdin.close()
        assert process.wait(15) == 0
        assert process.stderr.read().count(b"\n") == 1  # Only the startup line.


# Configuration and secrets


def test_key_is_sent_and_never_shown(stub: Stub, spawn: Spawn) -> None:
    mcp = spawn(EPSILON_API_URL=stub.url, EPSILON_API_KEY=KEY)
    mcp.initialize()
    assert not mcp.call("health")["isError"]
    stub.replies.put(api_error(400, "invalid_request", f"bad header Bearer {KEY}"))
    assert mcp.error("get_position")["message"] == "bad header Bearer [redacted]"
    stub.replies.put(Reply(401, KEY.encode()))
    assert mcp.error("get_position")["code"] == "unauthorized"
    mcp.request("tools/call", {"name": "nope"})
    while not stub.requests.empty():
        assert stub.requests.get_nowait().headers["authorization"] == f"Bearer {KEY}"
    assert mcp.close() == 0
    assert b"API key set" in mcp.stderr
    assert KEY.encode() not in mcp.stderr + mcp.raw_output


@pytest.mark.parametrize(
    "env",
    [
        {"EPSILON_API_URL": "ftp://" + KEY},
        {"EPSILON_API_URL": "127.0.0.1:8787/" + KEY},
        {"EPSILON_API_URL": f"http://user:{KEY}@localhost"},
        {"EPSILON_API_URL": "http://localhost/?key=" + KEY},
        {"EPSILON_API_URL": "http://localhost:99999/" + KEY},
        {"EPSILON_API_KEY": KEY + "\nX-Evil: 1"},
        {"EPSILON_API_KEY": KEY + "é"},
        {"EPSILON_API_TIMEOUT": KEY},
        {"EPSILON_API_TIMEOUT": "nan"},
        {"EPSILON_API_TIMEOUT": "0"},
    ],
)
def test_invalid_configuration(env: dict[str, str]) -> None:
    done = subprocess.run(
        [sys.executable, "-m", "epsilon_chess_mcp"],
        env=server_env(**env),
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        timeout=30,
    )
    assert done.returncode == 2 and done.stdout == ""
    assert next(iter(env)) in done.stderr and KEY not in done.stderr


def test_empty_variables_count_as_unset(spawn: Spawn) -> None:
    mcp = spawn(EPSILON_API_URL="", EPSILON_API_KEY="", EPSILON_API_TIMEOUT="")
    mcp.initialize()
    mcp.close()
    assert b"http://127.0.0.1:8787, API key not set" in mcp.stderr


def test_key_over_cleartext_http_warns(spawn: Spawn) -> None:
    mcp = spawn(EPSILON_API_URL="http://chess.example", EPSILON_API_KEY=KEY)
    mcp.initialize()
    mcp.close()
    assert b"unencrypted HTTP" in mcp.stderr


def test_command_line() -> None:
    def run(*args: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [sys.executable, "-m", "epsilon_chess_mcp", *args],
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            timeout=30,
        )

    assert run("--version").stdout == "0.1.0\n"
    assert "EPSILON_API_KEY" in run("--help").stdout
    assert run("--nope").returncode == 2
