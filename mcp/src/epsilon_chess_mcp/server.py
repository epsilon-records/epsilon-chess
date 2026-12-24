"""MCP over newline-delimited JSON-RPC 2.0.

Two protocol eras share the process, as the MCP versioning rules allow. Clients up to
2025-11-25 open with ``initialize``. From 2026-07-28 there is no handshake: every request
names its protocol version in ``_meta``, and ``server/discover`` replaces ``initialize``.
"""

from __future__ import annotations

import json
import os
import sys
import threading
from typing import Any, BinaryIO

from . import __version__
from .api import Api, ApiError
from .tools import TOOLS, Tool

MODERN_VERSIONS = ["2026-07-28"]
# 2025-03-26 is left out because it obliges servers to accept JSON-RPC batches.
LEGACY_VERSIONS = ["2025-11-25", "2025-06-18", "2024-11-05"]

PARSE_ERROR = -32700
INVALID_REQUEST = -32600
METHOD_NOT_FOUND = -32601
INVALID_PARAMS = -32602
INTERNAL_ERROR = -32603
UNSUPPORTED_VERSION = -32022

MAX_LINE_BYTES = 1024 * 1024
MAX_CONCURRENT_CALLS = 8
# On end of input, how long running calls may still deliver their results.
SHUTDOWN_GRACE = 5.0

META = "io.modelcontextprotocol/"
SERVER_INFO = {
    "name": "epsilon-chess",
    "title": "Epsilon Chess",
    "version": __version__,
}
CAPABILITIES: dict[str, Any] = {"tools": {}}
INSTRUCTIONS = (
    "Read-only chess tools backed by the Epsilon Chess engine. No game is stored: pass the"
    " whole position on every call, as an optional fen plus all moves played since."
)


class RpcError(Exception):
    def __init__(self, code: int, message: str, data: Any = None) -> None:
        super().__init__(message)
        self.code = code
        self.message = message
        self.data = data


class Server:
    def __init__(self, api: Api, reader: BinaryIO, writer: BinaryIO) -> None:
        self._api = api
        self._reader = reader
        self._writer = writer
        self._initialized = False
        # Guards the writer and the set of running calls, and signals when a call ends.
        self._changed = threading.Condition()
        self._running: set[str | int] = set()
        self._closed = False

    def run(self) -> None:
        """Serve until the client closes stdin."""
        while line := self._reader.readline(MAX_LINE_BYTES + 1):
            if len(line) > MAX_LINE_BYTES:
                while line and not line.endswith(b"\n"):
                    line = self._reader.readline(MAX_LINE_BYTES)
                self._send_error(
                    None,
                    RpcError(
                        INVALID_REQUEST, f"message exceeds {MAX_LINE_BYTES} bytes"
                    ),
                )
            elif line.strip():
                self._receive(line)
        with self._changed:
            self._changed.wait_for(lambda: not self._running, SHUTDOWN_GRACE)
            self._closed = (
                True  # Calls still running must not write during interpreter exit.
            )

    def _receive(self, line: bytes) -> None:
        try:
            message = json.loads(line.decode())
        except (ValueError, RecursionError):
            self._send_error(None, RpcError(PARSE_ERROR, "message is not valid JSON"))
            return
        request_id = message.get("id") if isinstance(message, dict) else None
        if type(request_id) not in (str, int):
            request_id = None
        try:
            if isinstance(message, list):
                raise RpcError(INVALID_REQUEST, "JSON-RPC batches are not supported")
            if not isinstance(message, dict) or message.get("jsonrpc") != "2.0":
                raise RpcError(
                    INVALID_REQUEST, 'message must be an object with "jsonrpc": "2.0"'
                )
            method = message.get("method")
            if method is None and ("result" in message or "error" in message):
                return  # A response, although this server never sends requests.
            if not isinstance(method, str):
                raise RpcError(INVALID_REQUEST, "method must be a string")
            params = message.get("params", {})
            if "id" not in message:
                self._notified(method, params)
                return
            if request_id is None:
                raise RpcError(INVALID_REQUEST, "id must be a string or an integer")
            if not isinstance(params, dict):
                raise RpcError(INVALID_PARAMS, "params must be an object")
            result = self._dispatch(request_id, method, params)
        except RpcError as error:
            self._send_error(request_id, error)
        else:
            if result is not None:
                self._send({"jsonrpc": "2.0", "id": request_id, "result": result})

    def _notified(self, method: str, params: Any) -> None:
        # Everything else, including notifications/initialized, needs no action.
        if method == "notifications/cancelled" and isinstance(params, dict):
            target = params.get("requestId")
            if type(target) in (str, int):
                with self._changed:
                    self._running.discard(target)
                    self._changed.notify_all()

    def _dispatch(
        self, request_id: str | int, method: str, params: dict[str, Any]
    ) -> dict[str, Any] | None:
        """Return the result, or ``None`` when a thread will send it later."""
        if method == "initialize":
            return self._initialize(params)
        modern = _is_modern(method, params)
        if not modern and method == "ping":
            return {}
        if method not in ("tools/list", "tools/call", "server/discover"):
            raise RpcError(METHOD_NOT_FOUND, f"method not found: {method[:80]}")
        if not modern and not self._initialized:
            raise RpcError(
                INVALID_PARAMS,
                f"send initialize first, or name a protocol version in _meta "
                f"({', '.join(MODERN_VERSIONS)})",
            )
        if method == "tools/call":
            self._start_call(request_id, params, modern)
            return None
        if method == "tools/list":
            if params.get("cursor") is not None:
                raise RpcError(
                    INVALID_PARAMS, "unknown cursor: the tool list has one page"
                )
            result: dict[str, Any] = {
                "tools": [tool.definition() for tool in TOOLS.values()]
            }
        else:
            result = {
                "supportedVersions": MODERN_VERSIONS,
                "capabilities": CAPABILITIES,
                "instructions": INSTRUCTIONS,
            }
        if modern:
            result |= {"ttlMs": 3_600_000, "cacheScope": "public"}
        return _finish(result, modern)

    def _initialize(self, params: dict[str, Any]) -> dict[str, Any]:
        version = params.get("protocolVersion")
        if not isinstance(version, str):
            raise RpcError(INVALID_PARAMS, "protocolVersion must be a string")
        self._initialized = True
        return {
            "protocolVersion": version
            if version in LEGACY_VERSIONS
            else LEGACY_VERSIONS[0],
            "capabilities": CAPABILITIES,
            "serverInfo": SERVER_INFO,
            "instructions": INSTRUCTIONS,
        }

    def _start_call(
        self, request_id: str | int, params: dict[str, Any], modern: bool
    ) -> None:
        name = params.get("name")
        tool = TOOLS.get(name) if isinstance(name, str) else None
        if tool is None:
            raise RpcError(INVALID_PARAMS, f"unknown tool: {str(name)[:80]}")
        arguments = params.get("arguments")
        if arguments is None:
            arguments = {}
        if not isinstance(arguments, dict):
            raise RpcError(INVALID_PARAMS, "arguments must be an object")
        with self._changed:
            if request_id in self._running:
                raise RpcError(
                    INVALID_REQUEST, "id belongs to a request that is still running"
                )
            # Counts threads, not self._running: a cancelled call occupies its thread until
            # the API answers.
            busy = sum(isinstance(t, _Call) for t in threading.enumerate())
            if busy < MAX_CONCURRENT_CALLS:
                self._running.add(request_id)
                _Call(self, request_id, tool, arguments, modern).start()
                return
        error = ApiError(
            "too_many_calls", f"{busy} calls are already running; retry shortly"
        )
        result = _finish(_error_result(error), modern)
        self._send({"jsonrpc": "2.0", "id": request_id, "result": result})

    def call(
        self, request_id: str | int, tool: Tool, arguments: dict[str, Any], modern: bool
    ) -> None:
        """Run one tool and send its result, unless it was cancelled. Runs in a thread."""
        reply: dict[str, Any] = {"jsonrpc": "2.0", "id": request_id}
        try:
            reply["result"] = _finish(_run(self._api, tool, arguments), modern)
        except Exception as error:  # A bug here must not leave the client waiting.
            print(
                f"epsilon-chess-mcp: {tool.name}: {type(error).__name__}",
                file=sys.stderr,
            )
            reply["error"] = {"code": INTERNAL_ERROR, "message": "internal error"}
        with self._changed:
            if request_id in self._running:
                self._send(reply)
                self._running.discard(request_id)
                self._changed.notify_all()

    def _send_error(self, request_id: str | int | None, error: RpcError) -> None:
        body: dict[str, Any] = {"code": error.code, "message": error.message}
        if error.data is not None:
            body["data"] = error.data
        self._send({"jsonrpc": "2.0", "id": request_id, "error": body})

    def _send(self, message: dict[str, Any]) -> None:
        # ASCII escapes keep every message on one line, whatever the text contains.
        data = json.dumps(message, separators=(",", ":")).encode() + b"\n"
        with self._changed:
            if self._closed:
                return
            try:
                self._writer.write(data)
                self._writer.flush()
            except BrokenPipeError:
                # The client is gone. Discard buffered output, or Python reports it at exit.
                self._closed = True
                os.dup2(os.open(os.devnull, os.O_WRONLY), self._writer.fileno())


class _Call(threading.Thread):
    def __init__(self, server: Server, *args: Any) -> None:
        super().__init__(target=server.call, args=args, daemon=True)


def _is_modern(method: str, params: dict[str, Any]) -> bool:
    """Check the ``_meta`` fields that 2026-07-28 requires; ``False`` for older requests."""
    meta = params.get("_meta")
    if not isinstance(meta, dict):
        meta = {}
    if META + "protocolVersion" not in meta and method != "server/discover":
        return False
    version = meta.get(META + "protocolVersion")
    if not isinstance(version, str):
        raise RpcError(INVALID_PARAMS, f"_meta must contain {META}protocolVersion")
    if version not in MODERN_VERSIONS:
        raise RpcError(
            UNSUPPORTED_VERSION,
            "Unsupported protocol version",
            {"supported": MODERN_VERSIONS, "requested": version[:80]},
        )
    if not isinstance(meta.get(META + "clientCapabilities"), dict):
        raise RpcError(INVALID_PARAMS, f"_meta must contain {META}clientCapabilities")
    return True


def _finish(result: dict[str, Any], modern: bool) -> dict[str, Any]:
    if modern:
        result |= {
            "resultType": "complete",
            "_meta": {META + "serverInfo": SERVER_INFO},
        }
    return result


def _run(api: Api, tool: Tool, arguments: dict[str, Any]) -> dict[str, Any]:
    if problem := tool.check(arguments):
        return _error_result(ApiError("invalid_arguments", problem))
    try:
        value = api.call(tool.path, None if tool.properties is None else arguments)
    except ApiError as error:
        return _error_result(error)
    return _tool_result(value, False)


def _error_result(error: ApiError) -> dict[str, Any]:
    """Keep the API's error shape, so that a model can read the code and correct itself."""
    detail: dict[str, Any] = {"code": error.code, "message": error.message}
    if error.status is not None:
        detail["status"] = error.status
    return _tool_result({"error": detail}, True)


def _tool_result(value: dict[str, Any], is_error: bool) -> dict[str, Any]:
    text = json.dumps(value, ensure_ascii=False, separators=(",", ":"), allow_nan=False)
    return {
        "content": [{"type": "text", "text": text}],
        "structuredContent": value,
        "isError": is_error,
    }
