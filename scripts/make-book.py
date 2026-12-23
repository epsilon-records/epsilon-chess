#!/usr/bin/env python3
"""Builds the engine's opening data from the Lichess chess-openings database (CC0).

  scripts/make-book.py <path to lichess-org/chess-openings> [stockfish]

Writes
  engine/data/openings.tsv  key<TAB>eco<TAB>name: the named position after each line
  engine/data/book.txt      key<TAB>uci:weight uci:weight ...: book moves up to 12 plies

`key` is the first four FEN fields with en passant only when a capture is legal (as
python-chess's epd() and the engine's repetition_key). Book moves are the database's
continuations that Stockfish rates within 30 centipawns of the best of them; the weight is
how many named lines pass through the move.
"""

import collections
import csv
import glob
import io
import os
import sys

import chess
import chess.engine
import chess.pgn

MAX_PLY = 12
MARGIN = 30
DEPTH = 12

src = sys.argv[1]
sf_path = sys.argv[2] if len(sys.argv) > 2 else "stockfish"

names = {}
children = collections.defaultdict(
    collections.Counter
)  # key -> uci -> lines through it
boards = {}
for path in sorted(glob.glob(os.path.join(src, "[a-e].tsv"))):
    with open(path, encoding="utf-8") as f:
        for row in csv.DictReader(f, delimiter="\t"):
            game = chess.pgn.read_game(io.StringIO(row["pgn"]))
            board = game.board()
            for ply, move in enumerate(game.mainline_moves()):
                if ply < MAX_PLY:
                    key = board.epd()
                    children[key][move.uci()] += 1
                    boards[key] = board.copy(stack=False)
                board.push(move)
            key = board.epd()
            if key not in names or len(row["name"]) < len(names[key][1]):
                names[key] = (row["eco"], row["name"])

engine = chess.engine.SimpleEngine.popen_uci(sf_path)
engine.configure({"Threads": 2, "Hash": 64})
book = {}
for i, (key, moves) in enumerate(sorted(children.items())):
    board = boards[key]
    scores = {}
    for uci in moves:
        b = board.copy(stack=False)
        b.push_uci(uci)
        info = engine.analyse(b, chess.engine.Limit(depth=DEPTH))
        scores[uci] = -info["score"].relative.score(mate_score=100000)
    best = max(scores.values())
    keep = {u: moves[u] for u, s in scores.items() if s >= best - MARGIN}
    book[key] = keep
    if i % 500 == 0:
        print(f"{i}/{len(children)} positions", file=sys.stderr)
engine.quit()

out = os.path.join(os.path.dirname(__file__), "..", "engine", "data")
with open(os.path.join(out, "openings.tsv"), "w", encoding="utf-8") as f:
    f.write(
        "# Opening names from lichess-org/chess-openings (CC0 1.0, public domain).\n"
    )
    for key in sorted(names):
        eco, name = names[key]
        f.write(f"{key}\t{eco}\t{name}\n")
with open(os.path.join(out, "book.txt"), "w", encoding="utf-8") as f:
    f.write(
        f"# Book moves from lichess-org/chess-openings (CC0 1.0), pruned with Stockfish depth {DEPTH} to within {MARGIN} cp.\n"
    )
    for key in sorted(book):
        f.write(
            key
            + "\t"
            + " ".join(f"{u}:{w}" for u, w in sorted(book[key].items()))
            + "\n"
        )
print(f"{len(names)} names, {len(book)} book positions", file=sys.stderr)
