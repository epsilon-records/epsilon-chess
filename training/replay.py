"""Practice corrections from game review in a local SQLite deck."""

import argparse
import sqlite3
import time
from pathlib import Path

import chess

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
            saved = db.execute("SELECT answer FROM cards WHERE position = ?", (position,)).fetchone()
            if saved[0] != answer:
                raise ValueError("Position already has a different correction")
    return bool(inserted)


def next_card(db, now):
    return db.execute(
        "SELECT position, played, answer, streak, due FROM cards "
        "WHERE due <= ? ORDER BY due, position LIMIT 1", (now,)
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
    parser.add_argument("--db", type=Path, default=Path.home() / ".epsilon-replay.sqlite3")
    commands = parser.add_subparsers(required=True, dest="command")
    create = commands.add_parser("add")
    for field in ("fen", "played", "answer"):
        create.add_argument(field)
    commands.add_parser("practice")
    db = None
    args = parser.parse_args()
    try:
        db = sqlite3.connect(args.db)
        initialize(db)
        if args.command == "add":
            added = add(db, args.fen, args.played, args.answer, int(time.time()))
            print("Added for review." if added else "Already saved. Schedule unchanged.")
        else:
            practice(db)
    except (ValueError, sqlite3.Error) as error:
        parser.error(str(error))
    except EOFError:
        pass
    finally:
        if db is not None:
            db.close()


if __name__ == "__main__":
    main()
