"""HTTP access to a running ``epsilon-api``. Never logs or reports the API key."""

from __future__ import annotations

import http.client
import ipaddress
import json
import re
import time
import urllib.error
import urllib.parse
import urllib.request
from collections.abc import Mapping
from typing import Any, NoReturn

from . import __version__

DEFAULT_URL = "http://127.0.0.1:8787"
# Above the API's default 35 s search limit, so its own 504 arrives first.
DEFAULT_TIMEOUT = 40.0
# The API's search limit can be configured up to 600 s.
MAX_TIMEOUT = 610.0
MAX_RESPONSE_BYTES = 4 * 1024 * 1024
MAX_MESSAGE_LENGTH = 500


class ConfigError(Exception):
    """An environment variable is invalid. The message never repeats its value."""


class ApiError(Exception):
    """A failed call, described by an API error code or one of this module's own."""

    def __init__(self, code: str, message: str, status: int | None = None) -> None:
        super().__init__(message)
        self.code = code
        self.message = message
        self.status = status


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    """Report 3xx as an error: following one could send the API key to another host."""

    def redirect_request(self, *args: Any, **kwargs: Any) -> None:
        return None


class Api:
    def __init__(
        self,
        url: str = DEFAULT_URL,
        key: str | None = None,
        timeout: float = DEFAULT_TIMEOUT,
    ) -> None:
        self._base, self._origin, loopback = _parse_url(url)
        if key is not None and not re.fullmatch(r"[\x21-\x7e]+", key):
            raise ConfigError("EPSILON_API_KEY must be printable ASCII without spaces")
        if not 1 <= timeout <= MAX_TIMEOUT:
            raise ConfigError(f"EPSILON_API_TIMEOUT must be 1..{MAX_TIMEOUT:g} seconds")
        self._key = key
        self._timeout = timeout
        self._cleartext_key = (
            bool(key) and not loopback and url.lower().startswith("http:")
        )
        handlers: list[urllib.request.BaseHandler] = [_NoRedirect()]
        if loopback:  # HTTP_PROXY must not capture requests to this machine.
            handlers.append(urllib.request.ProxyHandler({}))
        self._opener = urllib.request.build_opener(*handlers)

    @classmethod
    def from_env(cls, env: Mapping[str, str]) -> Api:
        """Read the configuration. Empty variables count as unset."""
        try:
            timeout = float(env.get("EPSILON_API_TIMEOUT") or DEFAULT_TIMEOUT)
        except ValueError:
            raise ConfigError(
                "EPSILON_API_TIMEOUT must be a number of seconds"
            ) from None
        url = env.get("EPSILON_API_URL") or DEFAULT_URL
        return cls(url, env.get("EPSILON_API_KEY") or None, timeout)

    def describe(self) -> str:
        """Summarize the configuration for the log."""
        text = f"{self._origin}, API key {'set' if self._key else 'not set'}"
        if self._cleartext_key:
            text += " (warning: the key is sent over unencrypted HTTP)"
        return text

    def call(self, path: str, body: Mapping[str, Any] | None) -> dict[str, Any]:
        """GET ``path``, or POST ``body`` to it, and return the JSON object in the reply."""
        headers = {
            "Accept": "application/json",
            "User-Agent": f"epsilon-chess-mcp/{__version__}",
        }
        data = None
        if body is not None:
            # Arguments within the tool limits always fit the API's 32,768-byte body limit.
            data = json.dumps(body).encode()
            headers["Content-Type"] = "application/json"
        request = urllib.request.Request(self._base + path, data=data, headers=headers)
        if self._key:
            request.add_unredirected_header("Authorization", f"Bearer {self._key}")
        deadline = time.monotonic() + self._timeout
        try:
            try:
                with self._opener.open(request, timeout=self._timeout) as response:
                    raw = _read(response, deadline)
            except urllib.error.HTTPError as error:
                with error:
                    self._raise_status(error.code, _read(error, deadline))
        except (OSError, http.client.HTTPException) as error:
            # URLError wraps failures while connecting; reads raise the original.
            reason = error.reason if isinstance(error, urllib.error.URLError) else error
            if isinstance(reason, TimeoutError):
                raise ApiError(
                    "api_timeout",
                    f"no complete response from the API within {self._timeout:g} s",
                ) from None
            detail = getattr(reason, "strerror", None) or type(reason).__name__
            raise ApiError(
                "api_unreachable",
                f"cannot reach the Epsilon Chess API at {self._origin} ({detail}); "
                "check that epsilon-api is running and EPSILON_API_URL is correct",
            ) from None
        try:
            value = json.loads(raw)
        except (ValueError, RecursionError):
            value = None
        if not isinstance(value, dict):
            raise ApiError("invalid_response", "the API reply is not a JSON object")
        return value

    def _raise_status(self, status: int, raw: bytes) -> NoReturn:
        try:
            detail = json.loads(raw)["error"]
            code, message = detail["code"], detail["message"]
        except (ValueError, KeyError, TypeError, RecursionError):
            code = message = None
        if isinstance(code, str) and isinstance(message, str):
            if self._key:  # In case a proxy echoes the request's credentials.
                code = code.replace(self._key, "[redacted]")
                message = message.replace(self._key, "[redacted]")
            raise ApiError(
                code[:MAX_MESSAGE_LENGTH], message[:MAX_MESSAGE_LENGTH], status
            )
        # Not the API's error format, so a proxy or another service replied.
        if status in (401, 403):
            raise ApiError(
                "unauthorized", "access denied; check EPSILON_API_KEY", status
            )
        if 300 <= status < 400:
            raise ApiError(
                "http_error",
                "redirects are not followed; point EPSILON_API_URL at the target",
                status,
            )
        raise ApiError("http_error", "unexpected reply; check EPSILON_API_URL", status)


def _read(response: Any, deadline: float) -> bytes:
    """Read a bounded body. The socket timeout alone would let a slow drip run forever."""
    raw = b""
    while chunk := response.read1(65_536):
        raw += chunk
        if len(raw) > MAX_RESPONSE_BYTES:
            raise ApiError(
                "invalid_response", f"the reply exceeds {MAX_RESPONSE_BYTES} bytes"
            )
        if time.monotonic() > deadline:
            raise TimeoutError
    return raw


def _parse_url(url: str) -> tuple[str, str, bool]:
    try:
        parts = urllib.parse.urlsplit(url)
        host = parts.hostname
        _ = parts.port  # Raises ValueError when out of range.
    except ValueError:
        raise ConfigError("EPSILON_API_URL is not a valid URL") from None
    if (
        parts.scheme not in ("http", "https")
        or not host
        or not re.fullmatch(r"[\x21-\x7e]+", url)
    ):
        raise ConfigError("EPSILON_API_URL must be an absolute http:// or https:// URL")
    if "@" in parts.netloc or parts.query or parts.fragment:
        raise ConfigError(
            "EPSILON_API_URL must not contain credentials, a query or a fragment; "
            "use EPSILON_API_KEY for a bearer token"
        )
    try:
        loopback = ipaddress.ip_address(host).is_loopback
    except ValueError:
        loopback = host == "localhost"
    return url.rstrip("/"), f"{parts.scheme}://{parts.netloc}", loopback
