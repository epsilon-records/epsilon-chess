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
before the command to select another deck. Re-adding a position keeps
the original mistake and schedule. A conflicting correction is rejected.
Positions ignore move counters and repetition history, so avoid exercises
that depend on draw claims.

## Import annotated mistakes

Save reviewed games as a local UTF-8 PGN file, with a blank line between
games. End each game’s movetext with a result (1-0, 0-1, 1/2-1/2 or
`*` for unfinished games). A Result header alone is insufficient. Run `python3 training/replay.py import-pgn reviewed.pgn`. For example,
the following game creates a card for Black before Nc6.

```pgn
1. f3 e5 2. g4 Nc6?? {[%correct d8h4]} *
```

Mark a mainline move for either side with `?` or `??` (or `$2` or `$4`).
The entire move comment must be one trainer-specific `[%correct MOVE]`
directive with a different legal UCI move from the pre-move position.
Missing, repeated or malformed directives are skipped. The importer never
infers answers from prose, variations or evaluations.

Only standard chess (Variant absent or Standard) is supported. Games with
reported parser errors, invalid starting boards, illegal or null mainline moves,
or continued play after an automatic draw are rejected in full. A draw
that still requires a claim does not end play. python-chess tolerates some malformed text and may ignore unknown
tokens. Review the input first. Use modest files because the importer keeps
candidate positions in memory until it can check for conflicting answers.

Added and unchanged count distinct positions. Skipped counts unusable
marked moves and positions with conflicting corrections in the file or
deck. Existing cards always keep their original schedule and answer.

See [Epsilon Neural v1](NEURAL.md) for the separate opt-in Rust self-play pilot.
