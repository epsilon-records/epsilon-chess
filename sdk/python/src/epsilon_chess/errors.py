"""Exceptions raised by the client. All derive from :class:`EpsilonChessError`."""

from __future__ import annotations


class EpsilonChessError(Exception):
    """Base class for every error raised by this package."""


class ValidationError(EpsilonChessError, ValueError):
    """Arguments break a documented API limit; no request was sent."""


class TransportError(EpsilonChessError):
    """No complete HTTP response was received (refused, reset, DNS, TLS)."""


class RequestTimeoutError(TransportError, TimeoutError):
    """The client-side socket timeout expired."""


class ResponseError(EpsilonChessError):
    """A successful response did not match the v1 contract."""


class HTTPStatusError(EpsilonChessError):
    """The server, or a proxy in front of it, returned a non-success status."""

    def __init__(
        self,
        message: str,
        *,
        status: int,
        body: bytes = b"",
        retry_after: int | None = None,
    ) -> None:
        super().__init__(message)
        self.status = status
        self.body = body
        self.retry_after = retry_after


class APIError(HTTPStatusError):
    """A documented API error: ``{"error": {"code": ..., "message": ...}}``.

    Codes this version does not know are raised as plain ``APIError``.
    """

    def __init__(
        self,
        code: str,
        message: str,
        *,
        status: int,
        body: bytes = b"",
        retry_after: int | None = None,
    ) -> None:
        super().__init__(
            f"{message} ({code}, HTTP {status})",
            status=status,
            body=body,
            retry_after=retry_after,
        )
        self.code = code
        self.message = message


class InvalidRequestError(APIError):
    """400 ``invalid_request``."""


class UnauthorizedError(APIError):
    """401 ``unauthorized``: the server requires an API key."""


class InvalidFenError(APIError):
    """400 ``invalid_fen``."""


class IllegalMoveError(APIError):
    """422 ``illegal_move``."""


class GameOverError(APIError):
    """422 ``game_over``."""


class PayloadTooLargeError(APIError):
    """413 ``payload_too_large``."""


class UnsupportedMediaTypeError(APIError):
    """415 ``unsupported_media_type``."""


class NotFoundError(APIError):
    """404 ``not_found``."""


class MethodNotAllowedError(APIError):
    """405 ``method_not_allowed``."""


class BusyError(APIError):
    """429 ``busy``: every search slot stayed occupied through all retries."""


class SearchTimeoutError(APIError):
    """504 ``timeout``: the search exceeded the server's own time limit."""


class InternalServerError(APIError):
    """500 ``internal_error``."""


ERROR_TYPES: dict[str, type[APIError]] = {
    "invalid_request": InvalidRequestError,
    "unauthorized": UnauthorizedError,
    "invalid_fen": InvalidFenError,
    "illegal_move": IllegalMoveError,
    "game_over": GameOverError,
    "payload_too_large": PayloadTooLargeError,
    "unsupported_media_type": UnsupportedMediaTypeError,
    "not_found": NotFoundError,
    "method_not_allowed": MethodNotAllowedError,
    "busy": BusyError,
    "timeout": SearchTimeoutError,
    "internal_error": InternalServerError,
}
