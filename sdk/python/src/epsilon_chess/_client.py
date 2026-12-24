"""Synchronous client built on :mod:`urllib`."""

from __future__ import annotations

import http.client
import ipaddress
import json
import random
import time
import unicodedata
import urllib.error
import urllib.parse
import urllib.request
from collections.abc import Iterable, Mapping
from typing import Any, TypeVar

from ._version import __version__
from .errors import (
    ERROR_TYPES,
    APIError,
    EpsilonChessError,
    HTTPStatusError,
    RequestTimeoutError,
    ResponseError,
    TransportError,
    ValidationError,
)
from .models import (
    Analysis,
    BestMove,
    EvalBreakdown,
    Health,
    LegalMoves,
    Model,
    MoveResult,
    Pgn,
    PositionState,
)

DEFAULT_BASE_URL = "http://127.0.0.1:8787"
# Above the server's default 35 s search limit, so its 504 arrives first.
DEFAULT_TIMEOUT = 40.0

MAX_BODY_BYTES = 32_768
MAX_FEN_LENGTH = 128
MAX_MOVES = 256
MAX_MOVE_LENGTH = 16
SEARCH_LIMITS = {
    "depth": (1, 16),
    "movetimeMs": (1, 30_000),
    "nodes": (1, 2_000_000),
    "elo": (1_000, 2_400),
}

_RETRY_STATUSES = frozenset({429, 502, 503})
_BACKOFF_BASE = 0.25
_BACKOFF_MAX = 8.0

M = TypeVar("M", bound=Model)


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    """Surface 3xx as errors: following one would turn POST into GET and could
    forward proxy credentials to another host."""

    def redirect_request(self, *args: Any, **kwargs: Any) -> None:
        return None


class Client:
    """Client for a running Epsilon Chess API server.

    The API is stateless: every call takes the whole position as an optional
    six-field ``fen`` (default: standard start) plus ``moves`` in SAN or UCI,
    replayed in order.

    :param base_url: server root, without ``/v1``; a proxy path prefix is allowed.
    :param timeout: seconds allowed for connecting and for each socket read.
    :param max_retries: extra attempts after 429, 502, 503 or a connection
        failure. Safe because no endpoint changes server state. Timeouts are
        never retried, since the server may still be searching.
    :param headers: sent with every request, for example credentials required by
        a reverse proxy. The API itself has no authentication.
    """

    def __init__(
        self,
        base_url: str = DEFAULT_BASE_URL,
        *,
        timeout: float = DEFAULT_TIMEOUT,
        max_retries: int = 2,
        headers: Mapping[str, str] | None = None,
    ) -> None:
        self.base_url, loopback = _check_base_url(base_url)
        if isinstance(timeout, bool) or not 0 < timeout < float("inf"):
            raise ValidationError(
                "timeout must be a positive, finite number of seconds"
            )
        if type(max_retries) is not int or max_retries < 0:
            raise ValidationError("max_retries must be a non-negative integer")
        self.timeout = timeout
        self.max_retries = max_retries
        self._headers = {
            "User-Agent": f"epsilon-chess-python/{__version__}",
            **(headers or {}),
        }
        handlers: list[urllib.request.BaseHandler] = [_NoRedirect()]
        if loopback:  # HTTP_PROXY must not capture requests to this machine.
            handlers.append(urllib.request.ProxyHandler({}))
        self._opener = urllib.request.build_opener(*handlers)
        self._closed = False

    def __enter__(self) -> Client:
        return self

    def __exit__(self, *exc_info: object) -> None:
        self.close()

    def close(self) -> None:
        """Reject further calls. No connection outlives a request."""
        self._closed = True

    def health(self) -> Health:
        """``GET /v1/health``: liveness and API version."""
        return self._call(Health, "/v1/health")

    def openapi(self) -> dict[str, Any]:
        """``GET /v1/openapi.json``: the server's OpenAPI 3.1 document."""
        document = self._request("/v1/openapi.json", None)
        if not isinstance(document, dict):
            raise ResponseError("OpenAPI document: expected object")
        return document

    def position(
        self, *, fen: str | None = None, moves: Iterable[str] = ()
    ) -> PositionState:
        """``POST /v1/position``: replay a position and return its full state."""
        return self._call(PositionState, "/v1/position", _position(fen, moves))

    def legal_moves(
        self, *, fen: str | None = None, moves: Iterable[str] = ()
    ) -> LegalMoves:
        """``POST /v1/legal-moves``: legal moves and draw claims."""
        return self._call(LegalMoves, "/v1/legal-moves", _position(fen, moves))

    def move(
        self, move: str, *, fen: str | None = None, moves: Iterable[str] = ()
    ) -> MoveResult:
        """``POST /v1/move``: apply one SAN or UCI ``move`` after ``moves``."""
        body = _position(fen, moves)
        body["move"] = _token(move, "move")
        return self._call(MoveResult, "/v1/move", body)

    def eval(
        self, *, fen: str | None = None, moves: Iterable[str] = ()
    ) -> EvalBreakdown:
        """``POST /v1/eval``: static classical evaluation breakdown, without search."""
        return self._call(EvalBreakdown, "/v1/eval", _position(fen, moves))

    def pgn(self, *, fen: str | None = None, moves: Iterable[str] = ()) -> Pgn:
        """``POST /v1/pgn``: export the game as PGN. The API does not import PGN."""
        return self._call(Pgn, "/v1/pgn", _position(fen, moves))

    def analyze(
        self,
        *,
        fen: str | None = None,
        moves: Iterable[str] = (),
        depth: int | None = None,
        movetime_ms: int | None = None,
        nodes: int | None = None,
        elo: int | None = None,
    ) -> Analysis:
        """``POST /v1/analyze``: explain the engine's decision.

        Give ``depth`` (1..16 plies) or ``movetime_ms`` (1..30000), not both; with
        neither, the server uses 8 plies and 1500 ms. ``nodes`` (1..2000000) caps
        the search and ``elo`` (1000..2400) is an uncalibrated strength cap.
        """
        body = _search(fen, moves, depth, movetime_ms, nodes, elo)
        return self._call(Analysis, "/v1/analyze", body)

    def bestmove(
        self,
        *,
        fen: str | None = None,
        moves: Iterable[str] = (),
        depth: int | None = None,
        movetime_ms: int | None = None,
        nodes: int | None = None,
        elo: int | None = None,
    ) -> BestMove:
        """``POST /v1/bestmove``: choose a move. Options are those of :meth:`analyze`.

        ``state`` describes the position searched; the chosen move is not applied.
        """
        body = _search(fen, moves, depth, movetime_ms, nodes, elo)
        return self._call(BestMove, "/v1/bestmove", body)

    def _call(self, model: type[M], path: str, body: dict[str, Any] | None = None) -> M:
        return model.from_dict(self._request(path, body))

    def _request(self, path: str, body: dict[str, Any] | None) -> object:
        if self._closed:
            raise EpsilonChessError("client is closed")
        data = None
        headers = {**self._headers, "Accept": "application/json"}
        if body is not None:
            data = json.dumps(body, separators=(",", ":")).encode()
            if len(data) > MAX_BODY_BYTES:
                raise ValidationError(
                    f"request body must not exceed {MAX_BODY_BYTES} bytes"
                )
            headers["Content-Type"] = "application/json"
        request = urllib.request.Request(
            self.base_url + path, data=data, headers=headers
        )
        attempt = 0
        while True:
            retry_after = None
            try:
                raw = self._send(request)
                break
            except HTTPStatusError as error:
                if attempt >= self.max_retries or error.status not in _RETRY_STATUSES:
                    raise
                retry_after = error.retry_after
            except RequestTimeoutError:
                raise
            except TransportError:
                if attempt >= self.max_retries:
                    raise
            time.sleep(_delay(attempt, retry_after))
            attempt += 1
        try:
            return json.loads(raw)
        except ValueError as error:
            raise ResponseError(f"{path}: response is not valid JSON") from error

    def _send(self, request: urllib.request.Request) -> bytes:
        try:
            with self._opener.open(request, timeout=self.timeout) as response:
                raw: bytes = response.read()
                return raw
        except urllib.error.HTTPError as error:
            with error:
                raise _status_error(error) from None
        except (OSError, http.client.HTTPException) as error:
            # URLError wraps failures while connecting; reads raise the original.
            reason = error.reason if isinstance(error, urllib.error.URLError) else error
            target = f"{request.get_method()} {request.full_url}"
            if isinstance(reason, TimeoutError):
                raise RequestTimeoutError(
                    f"{target} timed out after {self.timeout}s"
                ) from error
            raise TransportError(
                f"{target} failed: {reason or type(reason).__name__}"
            ) from error


def _status_error(error: urllib.error.HTTPError) -> HTTPStatusError:
    try:
        body = error.read()
    except (OSError, http.client.HTTPException):
        body = b""  # The status alone is still worth reporting.
    header = (error.headers.get("Retry-After") or "").strip()
    # HTTP dates are ignored: the normal backoff applies instead.
    retry_after = int(header) if header.isascii() and header.isdigit() else None
    try:
        detail = json.loads(body)["error"]
        code, message = detail["code"], detail["message"]
    except (ValueError, KeyError, TypeError):
        code = message = None
    if isinstance(code, str) and isinstance(message, str):
        kind = ERROR_TYPES.get(code, APIError)
        return kind(
            code, message, status=error.code, body=body, retry_after=retry_after
        )
    return HTTPStatusError(
        f"HTTP {error.code} {error.reason}".rstrip(),
        status=error.code,
        body=body,
        retry_after=retry_after,
    )


def _delay(attempt: int, retry_after: int | None) -> float:
    if retry_after is not None:
        return min(float(retry_after), _BACKOFF_MAX)
    ceiling = min(_BACKOFF_BASE * 2.0 ** min(attempt, 10), _BACKOFF_MAX)
    return ceiling * random.uniform(0.5, 1.0)


def _check_base_url(url: str) -> tuple[str, bool]:
    try:
        parts = urllib.parse.urlsplit(url)
        host = parts.hostname
        _ = parts.port  # Raises ValueError when out of range.
    except (ValueError, TypeError, AttributeError) as error:
        raise ValidationError(f"invalid base_url: {error}") from error
    if parts.scheme not in ("http", "https") or not host:
        raise ValidationError("base_url must be an absolute http:// or https:// URL")
    if "@" in parts.netloc or parts.query or parts.fragment:
        raise ValidationError(
            "base_url must not contain credentials, a query or a fragment"
        )
    try:
        loopback = ipaddress.ip_address(host).is_loopback
    except ValueError:
        loopback = host == "localhost"
    return url.rstrip("/"), loopback


def _token(value: object, name: str) -> str:
    if not isinstance(value, str):
        raise ValidationError(f"{name} must be a string")
    if not 1 <= len(value.encode("utf-8", "replace")) <= MAX_MOVE_LENGTH:
        raise ValidationError(f"{name} must be 1..{MAX_MOVE_LENGTH} bytes")
    if any(char.isspace() or unicodedata.category(char) == "Cc" for char in value):
        raise ValidationError(
            f"{name} must not contain whitespace or control characters"
        )
    return value


def _position(fen: str | None, moves: Iterable[str]) -> dict[str, Any]:
    body: dict[str, Any] = {}
    if fen is not None:
        if not isinstance(fen, str):
            raise ValidationError("fen must be a string")
        if not 1 <= len(fen.encode("utf-8", "replace")) <= MAX_FEN_LENGTH:
            raise ValidationError(f"fen must be 1..{MAX_FEN_LENGTH} bytes")
        body["fen"] = fen
    if isinstance(moves, (str, bytes)):  # Iterating "e4" would send "e" and "4".
        raise ValidationError(
            'moves must be a sequence of move strings, such as ["e4", "e5"]'
        )
    try:
        tokens = [_token(move, f"moves[{i}]") for i, move in enumerate(moves)]
    except TypeError as error:
        raise ValidationError("moves must be a sequence of move strings") from error
    if len(tokens) > MAX_MOVES:
        raise ValidationError(f"moves must not contain more than {MAX_MOVES} entries")
    if tokens:
        body["moves"] = tokens
    return body


def _search(
    fen: str | None,
    moves: Iterable[str],
    depth: int | None,
    movetime_ms: int | None,
    nodes: int | None,
    elo: int | None,
) -> dict[str, Any]:
    if depth is not None and movetime_ms is not None:
        raise ValidationError("choose either depth or movetime_ms, not both")
    body = _position(fen, moves)
    options = {"depth": depth, "movetimeMs": movetime_ms, "nodes": nodes, "elo": elo}
    for name, value in options.items():
        if value is None:
            continue
        low, high = SEARCH_LIMITS[name]
        label = "movetime_ms" if name == "movetimeMs" else name
        if type(value) is not int or not low <= value <= high:
            raise ValidationError(f"{label} must be an integer in {low}..{high}")
        body[name] = value
    return body
