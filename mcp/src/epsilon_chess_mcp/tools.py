"""Tool definitions, one per public API route, and validation of their arguments."""

from __future__ import annotations

import re
from collections.abc import Mapping
from dataclasses import dataclass
from typing import Any

Schema = dict[str, Any]

# These mirror the request schemas in api/openapi.yaml; tests fail if they drift.
_TOKEN: Schema = {
    "type": "string",
    "minLength": 1,
    "maxLength": 16,
    "pattern": r"^[^\s\x00-\x1F\x7F]+$",
}
_POSITION: dict[str, Schema] = {
    "fen": {
        "type": "string",
        "minLength": 1,
        "maxLength": 128,
        "description": "Canonical six-field FEN. Omit for the standard start position.",
    },
    "moves": {
        "type": "array",
        "maxItems": 256,
        "items": _TOKEN,
        "description": 'SAN or UCI moves replayed in order from fen, such as ["e4", "e7e5"].',
    },
}
_MOVE: Schema = {
    **_TOKEN,
    "description": "SAN or UCI move to apply after moves, such as Nf3.",
}
_SEARCH: dict[str, Schema] = {
    "depth": {
        "type": "integer",
        "minimum": 1,
        "maximum": 16,
        "description": "Search depth in plies. Do not combine with movetimeMs.",
    },
    "movetimeMs": {
        "type": "integer",
        "minimum": 1,
        "maximum": 30_000,
        "description": "Search time limit in milliseconds. Do not combine with depth.",
    },
    "nodes": {
        "type": "integer",
        "minimum": 1,
        "maximum": 2_000_000,
        "description": "Limit on searched nodes.",
    },
    "elo": {
        "type": "integer",
        "minimum": 1_000,
        "maximum": 2_400,
        "description": "Approximate, uncalibrated playing-strength cap.",
    },
}
_SEARCH_NOTE = (
    " Give depth or movetimeMs, not both; with neither, the search is limited to 8 plies"
    " and 1500 ms."
)


@dataclass(frozen=True)
class Tool:
    name: str
    title: str
    description: str
    path: str
    properties: Mapping[str, Schema] | None = None
    """Request fields of a POST route; ``None`` for a GET route."""
    required: tuple[str, ...] = ()

    @property
    def input_schema(self) -> Schema:
        schema: Schema = {
            "type": "object",
            "properties": dict(self.properties or {}),
            "additionalProperties": False,
        }
        if self.required:
            schema["required"] = list(self.required)
        return schema

    def definition(self) -> dict[str, Any]:
        return {
            "name": self.name,
            "title": self.title,
            "description": self.description,
            "inputSchema": self.input_schema,
            "annotations": {
                "title": self.title,
                "readOnlyHint": True,
                "destructiveHint": False,
                "idempotentHint": True,
                "openWorldHint": False,
            },
        }

    def check(self, arguments: Mapping[str, Any]) -> str | None:
        """Describe the first problem with ``arguments``, or return ``None``."""
        if problem := _check(arguments, self.input_schema, "arguments"):
            return problem
        # Stated in prose, because some clients reject schemas with a top-level "not".
        if "depth" in arguments and "movetimeMs" in arguments:
            return "choose either depth or movetimeMs, not both"
        return None


TOOLS = {
    tool.name: tool
    for tool in (
        Tool(
            "health",
            "API health",
            "Check that the Epsilon Chess API is up and get its version.",
            "/v1/health",
        ),
        Tool(
            "get_openapi",
            "API contract",
            "Get the API's full OpenAPI 3.1 document. It is long, and playing or analyzing chess"
            " does not need it.",
            "/v1/openapi.json",
        ),
        Tool(
            "get_position",
            "Get position",
            "Replay moves from a FEN and return the full state: board, FEN, side to move, check,"
            " legal moves, draw claims, history, result and opening.",
            "/v1/position",
            _POSITION,
        ),
        Tool(
            "legal_moves",
            "List legal moves",
            "List the legal moves and draw claims in a position. Shorter than get_position.",
            "/v1/legal-moves",
            _POSITION,
        ),
        Tool(
            "make_move",
            "Validate and apply a move",
            "Check that one move is legal and return it with the resulting state. An illegal move"
            " returns the error illegal_move. Nothing is stored: to continue the game, append the"
            " move to moves in the next call.",
            "/v1/move",
            {**_POSITION, "move": _MOVE},
            ("move",),
        ),
        Tool(
            "analyze_position",
            "Analyze position",
            "Search a position and explain the engine's choice: move, reasoning steps, line and"
            " evaluation. decision is null when the game is over." + _SEARCH_NOTE,
            "/v1/analyze",
            {**_POSITION, **_SEARCH},
        ),
        Tool(
            "best_move",
            "Choose best move",
            "Choose a move for the side to move. The move is not applied: state is the position"
            " searched. bestmove is 0000 when there is no legal move." + _SEARCH_NOTE,
            "/v1/bestmove",
            {**_POSITION, **_SEARCH},
        ),
        Tool(
            "evaluate_position",
            "Evaluate position",
            "Get the static classical evaluation, term by term, without searching.",
            "/v1/eval",
            _POSITION,
        ),
        Tool(
            "export_pgn",
            "Export PGN",
            "Export a game, given as moves from a FEN, as PGN text. PGN import is not available.",
            "/v1/pgn",
            _POSITION,
        ),
    )
}


def _check(value: Any, schema: Schema, name: str) -> str | None:
    """Validate against the JSON Schema keywords used above."""
    kind = schema["type"]
    if kind == "object":
        properties = schema["properties"]
        for key in schema.get("required", ()):
            if key not in value:
                return f"{key} is required"
        for key, item in value.items():
            if key not in properties:
                allowed = ", ".join(properties) or "none"
                return f"unknown argument {key[:40]!r}; allowed: {allowed}"
            if problem := _check(item, properties[key], key):
                return problem
    elif kind == "array":
        if not isinstance(value, list):
            return f"{name} must be an array"
        if len(value) > schema["maxItems"]:
            return f"{name} must not contain more than {schema['maxItems']} entries"
        for index, item in enumerate(value):
            if problem := _check(item, schema["items"], f"{name}[{index}]"):
                return problem
    elif kind == "string":
        if not isinstance(value, str):
            return f"{name} must be a string"
        low, high = schema["minLength"], schema["maxLength"]
        # The API counts UTF-8 bytes, which is never looser than counting characters.
        if not low <= len(value.encode("utf-8", "surrogatepass")) <= high:
            return f"{name} must be {low}..{high} bytes"
        if "pattern" in schema and not re.fullmatch(schema["pattern"], value):
            return f"{name} must not contain whitespace or control characters"
    else:
        low, high = schema["minimum"], schema["maximum"]
        # JSON Schema counts 3.0 as an integer, and so does the API; true is not one.
        whole = type(value) is int or (isinstance(value, float) and value.is_integer())
        if not whole or not low <= value <= high:
            return f"{name} must be an integer in {low}..{high}"
    return None
