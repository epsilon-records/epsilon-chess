"""Optional check against a real API server: set ``EPSILON_API_URL`` to run it."""

from __future__ import annotations

from collections.abc import Callable
import os

import pytest

from conftest import Mcp
from test_contract import SPEC

URL = os.environ.get("EPSILON_API_URL")
pytestmark = pytest.mark.skipif(not URL, reason="EPSILON_API_URL is not set")
MATED = ["f3", "e5", "g4", "Qh4#"]
MATE_IN_ONE = "6k1/5ppp/8/8/8/8/5PPP/R5K1 w - - 0 1"


def test_live_server(spawn: Callable[..., Mcp]) -> None:
    assert URL
    mcp = spawn(EPSILON_API_URL=URL)
    mcp.initialize()

    def value(name: str, **arguments: object) -> dict[str, object]:
        result = mcp.call(name, **arguments)
        assert not result["isError"], result
        found: dict[str, object] = result["structuredContent"]
        return found

    assert value("health")["apiVersion"] == "v1"
    assert value("get_openapi") == SPEC
    assert value("get_position", moves=["e4", "e7e5", "Nf3"])["side"] == "black"
    legal = value("legal_moves")["legal"]
    assert isinstance(legal, list) and len(legal) == 20
    applied = value("make_move", moves=["e4"], move="e5")["move"]
    assert isinstance(applied, dict) and applied["uci"] == "e7e5"
    decision = value("analyze_position", fen=MATE_IN_ONE, depth=3)["decision"]
    assert isinstance(decision, dict) and decision["uci"] == "a1a8"
    assert value("analyze_position", moves=MATED)["decision"] is None
    assert value("best_move", fen=MATE_IN_ONE, depth=3.0)["bestmove"] == "a1a8"
    assert value("best_move", movetimeMs=50, nodes=1000, elo=1500)["bestmove"] != "0000"
    assert value("evaluate_position")["evalKind"] == "classical-only"
    assert value("export_pgn", moves=MATED)["result"] == "0-1"

    assert mcp.error("make_move", move="e5")["code"] == "illegal_move"
    assert mcp.error("get_position", fen="nonsense")["code"] == "invalid_fen"
    assert mcp.error("make_move", moves=MATED, move="e4")["code"] == "game_over"
