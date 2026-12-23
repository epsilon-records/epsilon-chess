"""Optional check against a real server: set ``EPSILON_API_URL`` to run it."""

from __future__ import annotations

import os

import pytest

import epsilon_chess as ec

import contract

URL = os.environ.get("EPSILON_API_URL")
pytestmark = pytest.mark.skipif(not URL, reason="EPSILON_API_URL is not set")
MATED = ["f3", "e5", "g4", "Qh4#"]


def test_live_server() -> None:
    assert URL
    with ec.Client(URL) as client:
        assert client.health().api_version == "v1"
        assert client.openapi() == contract.SPEC

        state = client.position(moves=["e4", "e5", "Nf3"])
        assert state.side == "black" and [m.san for m in state.history] == [
            "e4",
            "e5",
            "Nf3",
        ]
        contract.validate(state.to_dict(), contract.SCHEMAS["PositionState"])
        assert len(client.legal_moves().legal) == 20
        applied = client.move("e5", moves=["e4"])
        assert applied.move.uci == "e7e5" and applied.state.side == "white"
        evaluation = client.eval()
        contract.validate(evaluation.to_dict(), contract.SCHEMAS["EvalBreakdown"])
        assert client.pgn(moves=MATED).result == "0-1"

        mate = "6k1/5ppp/8/8/8/8/5PPP/R5K1 w - - 0 1"
        analysis = client.analyze(fen=mate, depth=3)
        contract.validate(analysis.to_dict(), contract.SCHEMAS["AnalyzeResponse"])
        assert analysis.decision and analysis.decision.uci == "a1a8"
        best = client.bestmove(fen=mate, depth=3)
        assert best.bestmove == "a1a8" and best.state.fen == mate  # Not applied.
        assert client.analyze(moves=MATED).decision is None
        assert client.bestmove(moves=MATED).bestmove == "0000"

        with pytest.raises(ec.IllegalMoveError):
            client.position(moves=["e5"])
        with pytest.raises(ec.InvalidFenError):
            client.position(fen="nonsense")
        with pytest.raises(ec.GameOverError):
            client.move("e4", moves=MATED)
