from __future__ import annotations

from collections.abc import Callable, Iterator
from dataclasses import dataclass, field
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
import queue
import subprocess
import sys
import threading
from typing import Any

import pytest

MODERN = "2026-07-28"
LEGACY = "2025-11-25"
USER_AGENT = "epsilon-chess-mcp/"


def modern_meta(version: str = MODERN) -> dict[str, Any]:
    return {
        "io.modelcontextprotocol/protocolVersion": version,
        "io.modelcontextprotocol/clientCapabilities": {},
        "io.modelcontextprotocol/clientInfo": {"name": "tests", "version": "1"},
    }


@dataclass
class Reply:
    status: int = 200
    body: bytes = b'{"ok":true}'
    headers: dict[str, str] = field(default_factory=dict)
    gate: threading.Event | None = None
    """When given, the reply waits for this event."""


def api_error(status: int, code: str, message: str) -> Reply:
    return Reply(
        status, json.dumps({"error": {"code": code, "message": message}}).encode()
    )


@dataclass
class Request:
    method: str
    path: str
    headers: dict[str, str]
    body: Any


class Stub:
    """Loopback stand-in for epsilon-api: queued replies first, then ``{"ok":true}``."""

    def __init__(self) -> None:
        self.requests: queue.Queue[Request] = queue.Queue()
        self.replies: queue.Queue[Reply] = queue.Queue()
        self.gate = threading.Event()
        stub = self

        class Handler(BaseHTTPRequestHandler):
            def _serve(self) -> None:
                # Port scanners on shared machines must not consume queued replies.
                if not self.headers.get("User-Agent", "").startswith(USER_AGENT):
                    self.send_error(404)
                    return
                raw = self.rfile.read(int(self.headers.get("Content-Length", 0)))
                headers = {k.lower(): v for k, v in self.headers.items()}
                try:
                    reply = stub.replies.get_nowait()
                except queue.Empty:
                    reply = Reply()
                body = json.loads(raw) if raw else None
                stub.requests.put(Request(self.command, self.path, headers, body))
                if reply.gate:
                    reply.gate.wait(20)
                try:
                    self.send_response(reply.status)
                    for name, value in reply.headers.items():
                        self.send_header(name, value)
                    self.send_header("Content-Length", str(len(reply.body)))
                    self.end_headers()
                    self.wfile.write(reply.body)
                except ConnectionError:
                    pass  # The timeout test hangs up early.

            do_GET = do_POST = _serve

            def log_message(self, format: str, *args: Any) -> None:
                pass

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.url = f"http://127.0.0.1:{self.server.server_port}"
        self.thread = threading.Thread(target=self.server.serve_forever, args=(0.02,))
        self.thread.start()

    def close(self) -> None:
        self.gate.set()
        self.server.shutdown()
        self.server.server_close()
        self.thread.join()


def server_env(**extra: str) -> dict[str, str]:
    env = {k: v for k, v in os.environ.items() if not k.startswith("EPSILON_API_")}
    return {**env, **extra}


class Mcp:
    """The real server in a subprocess, driven over its stdin and stdout."""

    def __init__(self, **env: str) -> None:
        self.process = subprocess.Popen(
            [sys.executable, "-m", "epsilon_chess_mcp"],
            env=server_env(**env),
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        self.messages: queue.Queue[Any] = queue.Queue()
        self.raw_output = b""
        self.stderr = b""
        self.threads = [
            threading.Thread(target=t) for t in (self._read_out, self._read_err)
        ]
        for thread in self.threads:
            thread.start()
        self.next_id = 0

    def _read_out(self) -> None:
        assert self.process.stdout
        for line in self.process.stdout:
            self.raw_output += line
            self.messages.put(json.loads(line))

    def _read_err(self) -> None:
        assert self.process.stderr
        for line in self.process.stderr:
            self.stderr += line

    def send_raw(self, data: bytes) -> None:
        assert self.process.stdin
        self.process.stdin.write(data)
        self.process.stdin.flush()

    def send(self, message: Any) -> None:
        self.send_raw(json.dumps(message).encode() + b"\n")

    def receive(self) -> Any:
        return self.messages.get(timeout=15)

    def start(self, method: str, params: Any = None) -> int:
        self.next_id += 1
        message = {"jsonrpc": "2.0", "id": self.next_id, "method": method}
        self.send(message if params is None else {**message, "params": params})
        return self.next_id

    def request(self, method: str, params: Any = None) -> Any:
        request_id = self.start(method, params)
        reply = self.receive()
        assert reply["jsonrpc"] == "2.0" and reply["id"] == request_id
        return reply

    def initialize(self, version: str = LEGACY) -> Any:
        client = {"name": "tests", "version": "1"}
        reply = self.request(
            "initialize",
            {
                "protocolVersion": version,
                "capabilities": {},
                "clientInfo": client,
            },
        )
        self.send({"jsonrpc": "2.0", "method": "notifications/initialized"})
        return reply["result"]

    def call(self, name: str, **arguments: Any) -> Any:
        return self.request("tools/call", {"name": name, "arguments": arguments})[
            "result"
        ]

    def error(self, name: str, **arguments: Any) -> Any:
        result = self.call(name, **arguments)
        assert result["isError"] is True
        assert json.loads(result["content"][0]["text"]) == result["structuredContent"]
        return result["structuredContent"]["error"]

    def close(self) -> int:
        assert self.process.stdin
        self.process.stdin.close()
        try:
            return self.process.wait(15)
        finally:
            self.process.kill()
            for thread in self.threads:
                thread.join()


@pytest.fixture
def stub() -> Iterator[Stub]:
    server = Stub()
    yield server
    server.close()


@pytest.fixture
def spawn() -> Iterator[Callable[..., Mcp]]:
    started: list[Mcp] = []

    def start(**env: str) -> Mcp:
        started.append(Mcp(**env))
        return started[-1]

    yield start
    for mcp in started:
        if mcp.process.stdin and not mcp.process.stdin.closed:
            mcp.close()


@pytest.fixture
def mcp(stub: Stub, spawn: Callable[..., Mcp]) -> Mcp:
    """An initialized server connected to the stub."""
    server = spawn(EPSILON_API_URL=stub.url)
    server.initialize()
    return server
