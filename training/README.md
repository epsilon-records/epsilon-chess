# Mistake Replay

Use this standalone trainer after game review. Copy the standard chess FEN
immediately before your mistake, the move you played and the correction
you want to remember. Use UCI coordinates for both moves, including a
promotion suffix when needed (for example, e7e8q).

From the repository root with Python 3.10+ in a virtual environment, try
this example where Black missed mate in one.

```sh
python3 -m pip install -r training/requirements.txt
python3 training/replay.py add 'rnbqkbnr/pppp1ppp/8/4p3/6P1/5P2/PPPPP2P/RNBQKBNR b KQkq - 0 2' b8c6 d8h4
python3 training/replay.py practice
python3 -m unittest discover -s training
```

Practice shows the oldest due position first. Enter a move or press Return
to quit. Recalling the saved move schedules reviews after 1, 3, 7, 14 and
then 30 days, repeating at 30 days. A different legal move resets the
streak and schedules a retry in ten minutes. Illegal input leaves the
schedule unchanged. The trainer checks legality and exact recall only.
It cannot verify that the correction is best or recognize equivalent moves.

The local deck defaults to `~/.epsilon-replay.sqlite3`. Pass `--db PATH`
before either command to select another deck. Re-adding a position keeps
the original mistake and schedule. A conflicting correction is rejected.
Positions ignore move counters and repetition history, so avoid exercises
that depend on draw claims.
