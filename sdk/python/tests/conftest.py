from __future__ import annotations

from collections.abc import Iterator
from dataclasses import dataclass, field
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import threading
import time
from typing import Any

import pytest

import contract


@dataclass
class Request:
    method: str
    path: str
    headers: dict[str, str]
    body: Any


@dataclass
class Reply:
    status: int = 200
    body: bytes = b"{}"
    headers: dict[str, str] = field(default_factory=dict)
    delay: float = 0
    truncate: bool = False


def error(status: int, code: str, message: str = "nope", **headers: str) -> Reply:
    body = json.dumps({"error": {"code": code, "message": message}}).encode()
    return Reply(status, body, {k.replace("_", "-"): v for k, v in headers.items()})


class Stub:
    """Loopback server: queued replies first, then samples built from the contract."""

    def __init__(self) -> None:
        self.requests: list[Request] = []
        self.replies: list[Reply] = []
        stub = self

        class Handler(BaseHTTPRequestHandler):
            def _serve(self) -> None:
                # Port scanners on shared machines must not consume queued replies.
                if not self.headers.get("User-Agent", "").startswith(
                    "epsilon-chess-python/"
                ):
                    self.send_error(404)
                    return
                raw = self.rfile.read(int(self.headers.get("Content-Length", 0)))
                body = json.loads(raw) if raw else None
                headers = {k.lower(): v for k, v in self.headers.items()}
                stub.requests.append(Request(self.command, self.path, headers, body))
                if stub.replies:
                    reply = stub.replies.pop(0)
                else:
                    schema = contract.response_schema(self.command, self.path)
                    reply = Reply(body=json.dumps(contract.sample(schema)).encode())
                time.sleep(reply.delay)
                try:
                    self.send_response(reply.status)
                    for name, value in reply.headers.items():
                        self.send_header(name, value)
                    extra = 10 if reply.truncate else 0
                    self.send_header("Content-Length", str(len(reply.body) + extra))
                    self.end_headers()
                    self.wfile.write(reply.body)
                except ConnectionError:
                    pass  # The client gave up, as the timeout tests intend.

            do_GET = do_POST = _serve

            def log_message(self, format: str, *args: Any) -> None:
                pass

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.url = f"http://127.0.0.1:{self.server.server_port}"
        self.thread = threading.Thread(target=self.server.serve_forever, args=(0.02,))
        self.thread.start()

    def close(self) -> None:
        self.server.shutdown()
        self.server.server_close()
        self.thread.join()


@pytest.fixture
def stub() -> Iterator[Stub]:
    server = Stub()
    yield server
    server.close()


@pytest.fixture
def sleeps(monkeypatch: pytest.MonkeyPatch) -> list[float]:
    """Record retry delays instead of waiting."""
    recorded: list[float] = []

    class FakeTime:
        sleep = staticmethod(recorded.append)

    monkeypatch.setattr("epsilon_chess._client.time", FakeTime)
    return recorded
