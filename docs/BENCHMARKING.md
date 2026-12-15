# Benchmarking policy

## What we measure

1. **Correctness:** Rust tests, perft, UCI protocol behavior, legal moves and clean process exit.
2. **Speed:** nodes per second and search depth, recorded separately from playing strength.
3. **Playing strength:** paired games against fixed opponents and Stockfish-limited levels.
4. **Regression:** candidate versus baseline from the same opening suite, time control and hardware class.

## Rating interpretation

A Stockfish `UCI_Elo` gauntlet produces an approximate estimate on Stockfish's internal calibration scale. It is not interchangeable with Chess.com, FIDE, CCRL or TCEC ratings. Report the opponent levels, game count, time control and confidence interval every time.

The fitter uses a logistic Elo likelihood and a likelihood-ratio 95% interval. The interval is model-based and treats games as independent observations. Games paired from the same opening are correlated, so the reported interval can be optimistic; it is not a formal rating-list confidence interval. Use repeated runs and an independent rating-list methodology before making strong claims about playing strength.

**Anchor coverage matters:** when Epsilon scores 95% or more against the strongest tested level, the gauntlet is saturated at its upper end. Add stronger Stockfish anchors and rerun rather than treating the point estimate as well-bracketed. Likewise, add weaker anchors if the engine consistently loses to the weakest level.

## Regression interpretation

The pull-request regression match is a screening test, not a merge gate based on a small Elo delta. Correctness failures block changes; strength estimates are advisory until repeated at adequate sample size. Keep candidate and baseline on the same runner class and one thread per engine.

## Operational defaults

- Linux x86-64, GitHub-hosted Ubuntu 24.04.
- Stockfish anchors: 1700, 1900, 2100 and 2300 UCI_Elo.
- 200 games per level, evenly split between colors.
- 10+0.1 time control; keep settings fixed when comparing runs.
- One thread and 16 MB hash per engine.
- Two concurrent games.
- Paired openings from `scripts/openings.epd`.
- Save PGN and run metadata for every match.
