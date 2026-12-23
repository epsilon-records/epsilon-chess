"""Run against a local server: ``python examples/quickstart.py [base_url]``."""

import sys

from epsilon_chess import DEFAULT_BASE_URL, Client, EpsilonChessError, IllegalMoveError


def main() -> int:
    base_url = sys.argv[1] if len(sys.argv) > 1 else DEFAULT_BASE_URL
    try:
        with Client(base_url) as client:
            print("server", client.health().version)
            moves = ["e4", "e5"]
            try:
                client.move("Ke3", moves=moves)
            except IllegalMoveError as error:
                print("rejected:", error.message)
            decision = client.analyze(moves=moves, movetime_ms=250).decision
            if decision:
                print(f"{decision.san}: {decision.summary}")
                for note in decision.notes:
                    print(f"  {note.step}. {note.title}: {note.text}")
                moves.append(decision.san)
            print(client.pgn(moves=moves).pgn)
    except EpsilonChessError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
