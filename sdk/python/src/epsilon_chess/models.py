"""Immutable response models mirroring the schemas in ``api/openapi.yaml``.

JSON ``camelCase`` names become ``snake_case``; ``from``/``to`` become
``from_square``/``to_square``. Squares are 0..63 as sent by the engine.
"""

from __future__ import annotations

from dataclasses import dataclass, fields
from functools import lru_cache
from types import UnionType
from typing import (
    Any,
    Literal,
    Optional,
    TypeVar,
    Union,
    cast,
    get_args,
    get_origin,
    get_type_hints,
)

from .errors import ResponseError

Color = Literal["white", "black"]
PieceKind = Literal["pawn", "knight", "bishop", "rook", "queen", "king"]
Promotion = Literal["knight", "bishop", "rook", "queen"]
PgnResult = Literal["1-0", "0-1", "1/2-1/2", "*"]

M = TypeVar("M", bound="Model")


class Model:
    """Conversion between API JSON and the dataclasses below."""

    __slots__ = ()

    @classmethod
    def from_dict(cls: type[M], data: object) -> M:
        """Decode API JSON; unknown fields are ignored so v1 can grow.

        Raises :class:`ResponseError` for a missing or mistyped field.
        """
        return _decode_model(cls, data, cls.__name__)

    def to_dict(self) -> dict[str, Any]:
        """Return the API's JSON representation."""
        layout = _layout(cast(Any, type(self)))
        return {name: _encode(getattr(self, attr)) for attr, name, _ in layout}


_RENAMED = {"from_square": "from", "to_square": "to"}  # ``from`` is a Python keyword.


@lru_cache(maxsize=None)
def _layout(cls: Any) -> tuple[tuple[str, str, Any], ...]:
    hints = get_type_hints(cls)
    result = []
    for item in fields(cls):
        head, *rest = item.name.split("_")
        name = _RENAMED.get(item.name, head + "".join(part.title() for part in rest))
        result.append((item.name, name, hints[item.name]))
    return tuple(result)


def _decode_model(cls: type[M], data: object, path: str) -> M:
    if not isinstance(data, dict):
        raise ResponseError(f"{path}: expected object, got {type(data).__name__}")
    values = {}
    for attr, name, hint in _layout(cast(Any, cls)):
        if name not in data:
            raise ResponseError(f"{path}.{name}: missing field")
        values[attr] = _decode(hint, data[name], f"{path}.{name}")
    return cls(**values)


def _decode(hint: Any, value: object, path: str) -> Any:
    origin, args = get_origin(hint), get_args(hint)
    if origin in (Union, UnionType):  # Only Optional[X] is used.
        if value is None:
            return None
        return _decode(next(arg for arg in args if arg is not type(None)), value, path)
    if origin is Literal:
        if value in args:
            return value
        raise ResponseError(f"{path}: unexpected value {value!r}")
    if origin is tuple:
        if not isinstance(value, list):
            raise ResponseError(f"{path}: expected array, got {type(value).__name__}")
        if args[-1] is not Ellipsis and len(value) != len(args):
            raise ResponseError(f"{path}: expected {len(args)} items, got {len(value)}")
        return tuple(
            _decode(args[0], item, f"{path}[{i}]") for i, item in enumerate(value)
        )
    if issubclass(hint, Model):
        return _decode_model(hint, value, path)
    if type(value) is not hint:  # Exact, because bool is an int subclass.
        raise ResponseError(
            f"{path}: expected {hint.__name__}, got {type(value).__name__}"
        )
    return value


def _encode(value: Any) -> Any:
    if isinstance(value, Model):
        return value.to_dict()
    if isinstance(value, tuple):
        return [_encode(item) for item in value]
    return value


@dataclass(frozen=True, slots=True)
class Health(Model):
    status: str
    service: str
    version: str
    api_version: str


@dataclass(frozen=True, slots=True)
class Move(Model):
    uci: str
    san: str
    from_square: int
    to_square: int
    promotion: Optional[Promotion]
    castle: bool
    en_passant: bool


@dataclass(frozen=True, slots=True)
class GameResult(Model):
    """How the game ended. ``winner`` is ``None`` for a draw."""

    kind: str
    winner: Optional[Color]
    text: str


@dataclass(frozen=True, slots=True)
class Piece(Model):
    color: Color
    kind: PieceKind


@dataclass(frozen=True, slots=True)
class DrawClaim(Model):
    """An available draw claim; ``uci`` is the move needed to claim it, if any."""

    uci: Optional[str]
    reason: str


@dataclass(frozen=True, slots=True)
class HistoryItem(Model):
    uci: str
    san: str
    from_square: int
    to_square: int


@dataclass(frozen=True, slots=True)
class Opening(Model):
    eco: str
    name: str


@dataclass(frozen=True, slots=True)
class Reading(Model):
    position: int
    material: int
    white_strength: Optional[str]
    black_strength: Optional[str]
    white_target: Optional[str]
    black_target: Optional[str]
    white_minor_plan: Optional[str]
    black_minor_plan: Optional[str]


@dataclass(frozen=True, slots=True)
class PositionState(Model):
    """Full engine state. ``position`` is the UCI ``position`` command for replay."""

    fen: str
    side: Color
    in_check: bool
    fullmove: int
    halfmove: int
    board: tuple[Optional[Piece], ...]
    legal: tuple[Move, ...]
    draw_claims: tuple[DrawClaim, ...]
    history: tuple[HistoryItem, ...]
    result: Optional[GameResult]
    adjudicated: bool
    position: str
    position_explanation: Optional[str]
    reading: Optional[Reading]
    opening: Optional[Opening]


@dataclass(frozen=True, slots=True)
class LegalMoves(Model):
    fen: str
    side: Color
    in_check: bool
    result: Optional[GameResult]
    legal: tuple[Move, ...]
    draw_claims: tuple[DrawClaim, ...]


@dataclass(frozen=True, slots=True)
class MoveResult(Model):
    move: Move
    state: PositionState


@dataclass(frozen=True, slots=True)
class StepNote(Model):
    step: int
    title: str
    text: str
    decisive: bool


@dataclass(frozen=True, slots=True)
class Decision(Model):
    """The engine's chosen move and its reasoning trace."""

    uci: str
    san: str
    from_square: int
    to_square: int
    source: str
    label: str
    step: Optional[int]
    summary: str
    notes: tuple[StepNote, ...]
    line: str
    evaluation: Optional[str]


@dataclass(frozen=True, slots=True)
class Analysis(Model):
    """``decision`` is ``None`` when the game is over."""

    state: PositionState
    decision: Optional[Decision]


@dataclass(frozen=True, slots=True)
class BestMove(Model):
    """``bestmove`` is UCI, or ``"0000"`` (with ``san`` ``None``) when no move exists."""

    bestmove: str
    san: Optional[str]
    state: PositionState


@dataclass(frozen=True, slots=True)
class Pgn(Model):
    pgn: str
    result: PgnResult
    start_fen: str


@dataclass(frozen=True, slots=True)
class ScorePair(Model):
    """(middlegame, endgame) scores."""

    white: tuple[int, int]
    black: tuple[int, int]
    net: tuple[int, int]


@dataclass(frozen=True, slots=True)
class EvalTerms(Model):
    material: ScorePair
    position: ScorePair
    mobility: ScorePair
    pawns: ScorePair
    pieces: ScorePair
    king: ScorePair
    doubled_pawns: ScorePair
    isolated_pawns: ScorePair
    passed_pawns: ScorePair
    connected_pawns: ScorePair
    bishop_pair: ScorePair
    rook_open_file: ScorePair
    rook_semi_open_file: ScorePair
    rook_seventh: ScorePair
    king_shelter: ScorePair
    king_attacks: ScorePair


@dataclass(frozen=True, slots=True)
class EvalBreakdown(Model):
    fen: str
    side_to_move: Color
    eval_kind: str
    phase: int
    max_phase: int
    scale: int
    mg: int
    eg: int
    scaled_eg: int
    white_total: int
    tempo: int
    side_to_move_eval: int
    terms: EvalTerms
