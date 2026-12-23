"""Practice corrections from game review in a local SQLite deck."""

import argparse
import re
import sqlite3
import time
from pathlib import Path

import chess
import chess.pgn

DAYS = (1, 3, 7, 14, 30)
RETRY_SECONDS = 600


def initialize(db):
    db.execute("""CREATE TABLE IF NOT EXISTS cards (
        position TEXT PRIMARY KEY, played TEXT NOT NULL, answer TEXT NOT NULL,
        streak INTEGER NOT NULL, due INTEGER NOT NULL
    )""")


def legal_move(board, value):
    move = board.parse_uci(value)
    if not move:
        raise ValueError("Null moves are not allowed")
    return move.uci()


def add(db, fen, played, answer, now):
    board = chess.Board(fen)
    if not board.is_valid() or board.is_game_over():
        raise ValueError("Expected a valid, playable position")
    played = legal_move(board, played)
    answer = legal_move(board, answer)
    if played == answer:
        raise ValueError("The correction must differ from the mistake")
    # Ignore move counters and irrelevant en passant targets on re-import.
    position = board.epd()
    with db:
        inserted = db.execute(
            "INSERT INTO cards VALUES (?, ?, ?, 0, ?) ON CONFLICT(position) DO NOTHING",
            (position, played, answer, now),
        ).rowcount
        if not inserted:
            saved = db.execute(
                "SELECT answer FROM cards WHERE position = ?", (position,)
            ).fetchone()
            if saved[0] != answer:
                raise ValueError("Position already has a different correction")
    return bool(inserted)


class ReplayBuilder(chess.pgn.GameBuilder):
    # read_game creates a new visitor for each game. A Result header alone
    # cannot distinguish complete movetext from EOF inside a comment.
    finished = False

    def visit_result(self, result):
        if self.finished:
            self.handle_error(ValueError("Multiple game results"))
        self.finished = True
        super().visit_result(result)

    def visit_move(self, board, move):
        if self.finished:
            self.handle_error(ValueError("Move after game result"))
        # Check before pushing, while the parser still has repetition history.
        if len(self.variation_stack) == 1 and (
            not board.is_legal(move) or board.is_game_over()
        ):
            self.handle_error(ValueError("Illegal mainline move or game already over"))
        super().visit_move(board, move)

    def visit_comment(self, comment):
        if not self.finished:
            super().visit_comment(comment)

    def visit_nag(self, nag):
        if not self.finished:
            super().visit_nag(nag)

    def end_game(self):
        if not self.finished:
            self.handle_error(ValueError("Missing game termination marker"))

    def handle_error(self, error):
        # Reject the game without logging private game data.
        self.game.errors.append(error)


def correction(board, node):
    match = re.fullmatch(r"\s*\[%correct\s+(\S+)\]\s*", node.comment)
    if match:
        try:
            answer = legal_move(board, match[1])
        except ValueError:
            return None
        if answer == match[1] and answer != node.move.uci():
            return answer
    return None


def import_pgn(db, source, now):
    candidates = {}
    ambiguous = set()
    rejected_games = skipped = added = unchanged = 0
    while game := chess.pgn.read_game(source, Visitor=ReplayBuilder):
        if game.errors or game.headers.get("Variant", "Standard") != "Standard":
            rejected_games += 1
            continue
        board = game.board()
        if board.chess960 or not board.is_valid():
            rejected_games += 1
            continue
        for node in game.mainline():
            if node.nags & {chess.pgn.NAG_MISTAKE, chess.pgn.NAG_BLUNDER}:
                answer = correction(board, node)
                if not answer:
                    skipped += 1
                else:
                    position = board.epd()
                    previous = candidates.setdefault(
                        position, (board.fen(), node.move.uci(), answer)
                    )
                    if previous[2] != answer:
                        ambiguous.add(position)
            board.push(node.move)

    # Resolve conflicting annotations across games before writing any cards.
    for position, (fen, played, answer) in candidates.items():
        if position in ambiguous:
            skipped += 1
            continue
        try:
            if add(db, fen, played, answer, now):
                added += 1
            else:
                unchanged += 1
        except ValueError:
            skipped += 1
    return added, unchanged, skipped, rejected_games


def next_card(db, now):
    return db.execute(
        "SELECT position, played, answer, streak, due FROM cards "
        "WHERE due <= ? ORDER BY due, position LIMIT 1",
        (now,),
    ).fetchone()


def review(db, card, attempt, now):
    position, played, answer, streak, due = card
    correct = legal_move(chess.Board(position), attempt) == answer
    delay = DAYS[min(streak, len(DAYS) - 1)] * 86400 if correct else RETRY_SECONDS
    with db:
        changed = db.execute(
            "UPDATE cards SET streak = ?, due = ? WHERE position = ? AND due = ? AND due <= ?",
            (streak + 1 if correct else 0, now + delay, position, due, now),
        ).rowcount
        if not changed:
            raise ValueError("Card is no longer due")
    return correct, delay


def practice(db):
    while card := next_card(db, int(time.time())):
        position, played, answer, _, _ = card
        board = chess.Board(position)
        print(board.unicode(borders=True, orientation=board.turn))
        print("White to move" if board.turn else "Black to move")
        attempt = input("Your move (UCI, blank to quit): ").strip()
        if not attempt:
            return
        try:
            correct, delay = review(db, card, attempt, int(time.time()))
        except ValueError as error:
            print(error)
            continue
        print(f"Played {played}. Saved correction {answer}.")
        if correct:
            print(f"Correct. Next review in {delay // 86400} day(s).")
        else:
            print(f"Different move. Retry in {delay // 60} minutes.")
    print("No cards due.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--db", type=Path, default=Path.home() / ".epsilon-replay.sqlite3"
    )
    commands = parser.add_subparsers(required=True, dest="command")
    create = commands.add_parser("add")
    for field in ("fen", "played", "answer"):
        create.add_argument(field)
    commands.add_parser("import-pgn").add_argument("path", type=Path)
    commands.add_parser("practice")
    db = None
    args = parser.parse_args()
    try:
        db = sqlite3.connect(args.db)
        initialize(db)
        if args.command == "add":
            added = add(db, args.fen, args.played, args.answer, int(time.time()))
            print(
                "Added for review." if added else "Already saved. Schedule unchanged."
            )
        elif args.command == "import-pgn":
            with args.path.open(encoding="utf-8-sig") as source:
                added, unchanged, skipped, rejected = import_pgn(
                    db, source, int(time.time())
                )
            print(
                f"Added {added}, unchanged {unchanged}, skipped {skipped}, rejected games {rejected}."
            )
        else:
            practice(db)
    except (OSError, ValueError, sqlite3.Error) as error:
        parser.error(str(error))
    except EOFError:
        pass
    finally:
        if db is not None:
            db.close()


if __name__ == "__main__":
    main()
