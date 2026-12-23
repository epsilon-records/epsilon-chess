from __future__ import annotations

import json
import socket
from typing import Any

import pytest

import epsilon_chess as ec
from epsilon_chess import Client
from epsilon_chess.errors import ERROR_TYPES

import contract
from conftest import Reply, Stub, error


@pytest.mark.parametrize("code", ERROR_TYPES)
def test_api_errors(code: str, stub: Stub) -> None:
    stub.replies = [error(418, code, "why")]
    with pytest.raises(ec.APIError) as caught:
        Client(stub.url).position()
    assert type(caught.value) is ERROR_TYPES[code]
    assert (caught.value.status, caught.value.code, caught.value.message) == (
        418,
        code,
        "why",
    )
    assert "why" in str(caught.value) and len(stub.requests) == 1


def test_unknown_code_and_non_contract_errors(stub: Stub) -> None:
    client = Client(stub.url, max_retries=0)
    stub.replies = [error(400, "brand_new")]
    with pytest.raises(ec.APIError) as unknown:
        client.health()
    assert type(unknown.value) is ec.APIError
    for body in (
        b"<html>bad gateway</html>",
        b"[]",
        b'{"error":"x"}',
        b'{"error":{}}',
        b"\xff",
    ):
        stub.replies = [Reply(502, body)]
        with pytest.raises(ec.HTTPStatusError) as caught:
            client.health()
        assert not isinstance(caught.value, ec.APIError)
        assert (caught.value.status, caught.value.body) == (502, body)


@pytest.mark.parametrize("body", [b"", b"nope", b"[]", b'{"status":"ok"}', b"\xff"])
def test_bad_success_body(body: bytes, stub: Stub) -> None:
    stub.replies = [Reply(200, body)]
    with pytest.raises(ec.ResponseError):
        Client(stub.url).health()


@pytest.mark.parametrize(
    "change",
    [
        {"side": "red"},
        {"inCheck": 1},
        {"fullmove": True},
        {"legal": {}},
        {"board": [{}]},
        {"reading": []},
        {"fen": None},
    ],
)
def test_mistyped_field(change: dict[str, Any]) -> None:
    data = contract.sample(contract.SCHEMAS["PositionState"])
    with pytest.raises(ec.ResponseError, match=next(iter(change))):
        ec.PositionState.from_dict({**data, **change})
    with pytest.raises(ec.ResponseError, match="expected 2 items"):
        ec.ScorePair.from_dict({"white": [1], "black": [1, 2], "net": [1, 2]})


def test_retries_then_succeeds(stub: Stub, sleeps: list[float]) -> None:
    stub.replies = [error(429, "busy"), Reply(503, b"")]
    assert Client(stub.url).bestmove(depth=1).bestmove == "e2e4"
    assert [r.body for r in stub.requests] == [{"depth": 1}] * 3
    assert 0.125 <= sleeps[0] <= 0.25 <= sleeps[1] <= 0.5


def test_retries_run_out(stub: Stub, sleeps: list[float]) -> None:
    stub.replies = [error(429, "busy")] * 3
    with pytest.raises(ec.BusyError):
        Client(stub.url).analyze()
    assert (len(stub.requests), len(sleeps)) == (3, 2)


@pytest.mark.parametrize(
    "header,low,high",
    [
        ("3", 3, 3),
        ("9999", 8, 8),
        ("-1", 0.125, 0.25),
        ("Wed, 21 Oct 2026 07:28:00 GMT", 0.125, 0.25),
    ],
)
def test_retry_after(
    header: str, low: float, high: float, stub: Stub, sleeps: list[float]
) -> None:
    stub.replies = [error(429, "busy", Retry_After=header)]
    Client(stub.url).health()
    assert low <= sleeps[0] <= high


@pytest.mark.parametrize("status,code", [(504, "timeout"), (500, "internal_error")])
def test_not_retried(status: int, code: str, stub: Stub, sleeps: list[float]) -> None:
    stub.replies = [error(status, code)]
    with pytest.raises(ec.APIError):
        Client(stub.url).analyze()
    assert (len(stub.requests), sleeps) == (1, [])


def test_client_timeout_is_not_retried(stub: Stub, sleeps: list[float]) -> None:
    stub.replies = [Reply(delay=1)]
    with pytest.raises(ec.RequestTimeoutError) as caught:
        Client(stub.url, timeout=0.2).health()
    assert isinstance(caught.value, TimeoutError)
    assert sleeps == []  # Every retry is preceded by a sleep.


def test_connection_failures(stub: Stub, sleeps: list[float]) -> None:
    with socket.socket() as unused:
        unused.bind(("127.0.0.1", 0))  # Bound but not listening, so it refuses.
        with pytest.raises(ec.TransportError, match="GET http://127"):
            Client(f"http://127.0.0.1:{unused.getsockname()[1]}").health()
    assert len(sleeps) == 2
    stub.replies = [Reply(truncate=True)]
    Client(stub.url).health()  # A truncated response is retried too.
    assert len(stub.requests) == 2


def test_redirect_is_not_followed(stub: Stub) -> None:
    stub.replies = [Reply(302, b"", {"Location": f"{stub.url}/v1/health"})]
    with pytest.raises(ec.HTTPStatusError) as caught:
        Client(stub.url, headers={"Authorization": "Bearer x"}).position()
    assert caught.value.status == 302 and len(stub.requests) == 1


def test_headers_prefix_and_proxy_bypass(
    stub: Stub, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setenv("http_proxy", "http://127.0.0.1:1")
    monkeypatch.delenv("no_proxy", raising=False)
    stub.replies = [Reply(body=json.dumps({"openapi": "3.1.0"}).encode())]
    client = Client(
        stub.url + "/chess/", headers={"Authorization": "Bearer x"}, max_retries=0
    )
    assert client.openapi() == {"openapi": "3.1.0"}
    (request,) = stub.requests
    assert request.path == "/chess/v1/openapi.json"
    assert request.headers["authorization"] == "Bearer x"
    assert request.headers["user-agent"] == f"epsilon-chess-python/{ec.__version__}"


def test_close(stub: Stub) -> None:
    with Client(stub.url) as client:
        client.health()
    with pytest.raises(ec.EpsilonChessError, match="closed"):
        client.health()


@pytest.mark.parametrize(
    "kwargs",
    [
        {"depth": 0},
        {"depth": 17},
        {"depth": True},
        {"depth": 2.0},
        {"movetime_ms": 30_001},
        {"nodes": 2_000_001},
        {"elo": 999},
        {"depth": 1, "movetime_ms": 1},
        {"fen": ""},
        {"fen": "x" * 129},
        {"fen": 1},
        {"moves": "e4"},
        {"moves": None},
        {"moves": [1]},
        {"moves": [""]},
        {"moves": ["e 4"]},
        {"moves": ["e4\x00"]},
        {"moves": ["x" * 17]},
        {"moves": ["é" * 9]},
        {"moves": ["e4"] * 257},
    ],
)
def test_invalid_arguments_send_nothing(kwargs: dict[str, Any], stub: Stub) -> None:
    client = Client(stub.url)
    for call in (client.analyze, client.bestmove):
        with pytest.raises(ec.ValidationError) as caught:
            call(**kwargs)
        assert isinstance(caught.value, ValueError)
    assert stub.requests == []


@pytest.mark.parametrize(
    "url",
    [
        "",
        "127.0.0.1:8787",
        "ftp://host",
        "http://",
        "http://u:p@host",
        "http://h?x=1",
        "http://h:99999",
    ],
)
def test_invalid_base_url(url: str) -> None:
    with pytest.raises(ec.ValidationError):
        Client(url)


@pytest.mark.parametrize(
    "kwargs",
    [
        {"timeout": 0},
        {"timeout": float("nan")},
        {"timeout": float("inf")},
        {"max_retries": -1},
        {"max_retries": 1.5},
    ],
)
def test_invalid_options(kwargs: dict[str, Any]) -> None:
    with pytest.raises(ec.ValidationError):
        Client(**kwargs)
