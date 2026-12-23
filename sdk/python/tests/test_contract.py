"""The client must stay in step with ``api/openapi.yaml``."""

from __future__ import annotations

from collections.abc import Callable
import inspect
from typing import Any, get_args

import pytest

import epsilon_chess
from epsilon_chess import Client, ResponseError, _client, models
from epsilon_chess.errors import ERROR_TYPES
from epsilon_chess.models import Model

import contract
from conftest import Stub

MODELS: dict[str, type[Model]] = {
    "HealthResponse": models.Health,
    "Move": models.Move,
    "Result": models.GameResult,
    "Piece": models.Piece,
    "DrawClaim": models.DrawClaim,
    "HistoryItem": models.HistoryItem,
    "Opening": models.Opening,
    "Reading": models.Reading,
    "PositionState": models.PositionState,
    "LegalMovesResponse": models.LegalMoves,
    "MoveResponse": models.MoveResult,
    "StepNote": models.StepNote,
    "Decision": models.Decision,
    "AnalyzeResponse": models.Analysis,
    "BestMoveResponse": models.BestMove,
    "PgnResponse": models.Pgn,
    "ScorePair": models.ScorePair,
    "EvalTerms": models.EvalTerms,
    "EvalBreakdown": models.EvalBreakdown,
}
WITHOUT_MODEL = {
    "ErrorResponse",
    "MoveToken",
    "PositionRequest",
    "MoveRequest",
    "SearchRequest",
    "NullableResult",
    "NullableReading",
    "NullableOpening",
    "NullableDecision",
}

POSITION: dict[str, Any] = {
    "fen": "8/8/8/8/8/8/8/K1k5 w - - 0 1",
    "moves": ["Ka2", "c1c2"],
}
SEARCH = {**POSITION, "depth": 3, "nodes": 1000, "elo": 1500}
CALLS: dict[tuple[str, str], tuple[Callable[[Client], Any], Any]] = {
    ("get", "/v1/health"): (lambda c: c.health(), None),
    ("get", "/v1/openapi.json"): (lambda c: c.openapi(), None),
    ("post", "/v1/position"): (lambda c: c.position(**POSITION), POSITION),
    ("post", "/v1/legal-moves"): (lambda c: c.legal_moves(**POSITION), POSITION),
    ("post", "/v1/move"): (
        lambda c: c.move("Kb3", **POSITION),
        {**POSITION, "move": "Kb3"},
    ),
    ("post", "/v1/eval"): (lambda c: c.eval(**POSITION), POSITION),
    ("post", "/v1/pgn"): (lambda c: c.pgn(**POSITION), POSITION),
    ("post", "/v1/analyze"): (lambda c: c.analyze(**SEARCH), SEARCH),
    ("post", "/v1/bestmove"): (
        lambda c: c.bestmove(movetime_ms=50),
        {"movetimeMs": 50},
    ),
}


def test_every_operation_and_schema_is_covered() -> None:
    documented = {
        (m, path) for path, item in contract.SPEC["paths"].items() for m in item
    }
    assert set(CALLS) == documented
    assert set(MODELS) | WITHOUT_MODEL == set(contract.SCHEMAS)


@pytest.mark.parametrize("method,path", CALLS)
def test_operation(method: str, path: str, stub: Stub) -> None:
    call, expected = CALLS[method, path]
    with Client(stub.url) as client:
        result = call(client)
    (request,) = stub.requests
    assert (request.method.lower(), request.path, request.body) == (
        method,
        path,
        expected,
    )
    if expected is not None:
        assert request.headers["content-type"] == "application/json"
        contract.validate(request.body, contract.request_schema(path))
    schema = contract.response_schema(method.upper(), path)
    data = result if isinstance(result, dict) else result.to_dict()
    assert data == contract.sample(schema)


@pytest.mark.parametrize("null", [False, True])
@pytest.mark.parametrize("name", MODELS)
def test_model_round_trip(name: str, null: bool) -> None:
    schema = contract.SCHEMAS[name]
    if "oneOf" in schema:
        schema = schema["oneOf"][-1]
    data = contract.sample(schema, null=null)
    contract.validate(data, schema)
    assert MODELS[name].from_dict(data).to_dict() == data
    # Every property is required by both sides, and additions are tolerated.
    assert set(schema["required"]) == set(schema["properties"])
    MODELS[name].from_dict({**data, "addedLater": 1})
    for key in data:
        with pytest.raises(ResponseError, match=key):
            MODELS[name].from_dict({k: v for k, v in data.items() if k != key})


def test_enums_and_limits() -> None:
    props = {
        name: schema.get("properties", {}) for name, schema in contract.SCHEMAS.items()
    }
    piece = contract.SCHEMAS["Piece"]["oneOf"][-1]["properties"]
    for literal, schema in [
        (models.Color, props["PositionState"]["side"]),
        (models.Color, piece["color"]),
        (models.PieceKind, piece["kind"]),
        (models.Promotion, props["Move"]["promotion"]["oneOf"][-1]),
        (models.PgnResult, props["PgnResponse"]["result"]),
    ]:
        assert set(get_args(literal)) == set(schema["enum"])
    codes = props["ErrorResponse"]["error"]["properties"]["code"]["enum"]
    assert set(ERROR_TYPES) == set(codes)

    search = props["SearchRequest"]
    assert set(search) == {"fen", "moves", *_client.SEARCH_LIMITS}
    for name, limits in _client.SEARCH_LIMITS.items():
        assert limits == (search[name]["minimum"], search[name]["maximum"])
    assert search["fen"]["maxLength"] == _client.MAX_FEN_LENGTH
    assert search["moves"]["maxItems"] == _client.MAX_MOVES
    assert contract.SCHEMAS["MoveToken"]["maxLength"] == _client.MAX_MOVE_LENGTH
    too_large = contract.SPEC["components"]["responses"]["PayloadTooLarge"][
        "description"
    ]
    assert str(_client.MAX_BODY_BYTES) in too_large
    assert contract.SPEC["servers"][0]["url"] == epsilon_chess.DEFAULT_BASE_URL


def test_public_methods_are_documented() -> None:
    for name, member in inspect.getmembers(Client, inspect.isfunction):
        assert name.startswith("_") or member.__doc__, name
