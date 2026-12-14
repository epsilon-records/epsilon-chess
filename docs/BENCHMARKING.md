# Benchmarking policy

## What we measure

1. **Correctness:** Rust tests, perft, UCI protocol behavior, legal moves and clean process exit.
2. **Speed:** nodes per second and search depth, recorded separately from playing strength.
3. **Playing strength:** paired games against fixed opponents and Stockfish-limited levels.
4. **Regression:** candidate versus baseline from the same opening suite, time control and hardware class.

## Rating interpretation

A Stockfish `UCI_Elo` gauntlet produces an approximate estimate on Stockfish's internal calibration scale. It is not interchangeable with Chess.com, FIDE, CCRL or TCEC ratings. Report the opponent levels, game count, time control and confidence interval every time.

The current Elo fitter uses a logistic Elo likelihood and a likelihood-ratio interval. It treats games as independent observations; opening-pair dependence and engine/hardware effects can make the interval optimistic. For publication-quality ratings, use a larger paired sample and an independent rating-list methodology.

## Regression interpretation

The pull-request regression match is a screening test, not a merge gate based on a small Elo delta. Correctness failures block changes; strength estimates are advisory until repeated at adequate sample size. Keep candidate and baseline on the same runner class and one thread per engine.

## Operational defaults

- Linux x86-64, runners.io 4-vCPU Ubuntu 24.04.
- One thread and 16 MB hash per engine for the Stockfish gauntlet.
- Two concurrent games.
- Paired openings with both colors.
- Save PGN and run metadata for every match.
