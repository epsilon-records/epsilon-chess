# Epsilon Engine accuracy calibration

## Purpose

This model estimates expected game score from Epsilon Engine centipawn
evaluations. It does not reproduce Chess.com or Lichess accuracy percentages.
The model is fitted to real outcomes from public rated rapid games and checked
on held-out games.

## Dataset and sampling

The workflow reads a 256 MiB byte-range prefix of the October 2026 standard rated
PGN export from the [Lichess Open Database](https://database.lichess.org/),
published under CC0. Recent monthly archives are about 31 GB compressed, so the
workflow deliberately avoids downloading the full archive.

The parser scans up to the first 1,000,000 games in that chronological prefix.
It filters to standard rapid games (base time 600–1,800 seconds) with both
players rated 1,800–2,500. A deterministic reservoir sample selects 250
eligible games, then six evenly spaced positions per game. The seed and byte
prefix SHA-256 are stored in the output artifact.

This is a bounded sample from one month, not a random sample of all Lichess
games. The chronological prefix and selected rating/time-control population
are limitations and must be considered when interpreting the fitted model.

## Evaluation and fitting

Each sampled position is evaluated by a small Rust calibration runner that calls
the same `ProcedureEngine::decide` path and `ProcedureLimits::fixed(depth)` as
Game Analysis. It receives the same complete `fen <standard-start-fen> moves ...` position
command emitted by `GameRecord`, so the position history is preserved. The procedure creates a fresh searcher for each
position, uses the same mate-search path, and emits the same one-decimal pawn
string consumed by the app. The calibration parser mirrors the app's numeric
filter: mate and missing evaluations are omitted, and numeric values are
converted back to centipawns in ten-centipawn increments.

The target is the eventual game score (win = 1, draw = 0.5, loss = 0) from the
position's side-to-move perspective. Positions for which Game Analysis would
omit a mate or missing evaluation are excluded from fitting and validation. Fit a one-parameter logistic curve:

`expectedScore(cp) = 1 / (1 + exp(-k * clamp(cp, -1000, 1000)))`

The slope `k` is fitted by minimizing binary cross-entropy with the fractional
draw target. Split by game ID (80% training / 20% validation), so positions
from one game cannot leak across both sets.

## Game-level accuracy definition

For a move, let `before` be the calibrated expected score for the mover before
the move. Let `after` be the mover's calibrated expected score after the move,
using the complement of the opponent-to-move score:

`expectedBeforeForMover = sigmoid(k * cpBefore)`

`expectedAfterForMover = sigmoid(-k * cpAfterForOpponent)`

`moveRetention = 100 * min(1, expectedAfterForMover / expectedBeforeForMover)`

The game estimate is the harmonic mean of rated move-retention values. Missing
or non-numeric evaluations are omitted; if no moves can be rated, no score is
shown. Improvements are capped at 100. This is an Epsilon-specific
expected-score-retention metric, not a Lichess or Chess.com score.

## Acceptance checks

- Calibration depth must match the app's review depth (currently 4).
- At least 500 training positions and 100 validation positions.
- Validation Brier score must beat a constant predictor fitted to the training
  set.
- The artifact records source archive, prefix byte count and SHA-256, engine
  source revision and depth, sample sizes, seed, rating range, time-control
  filter, fitted parameter, train log loss, validation log loss, and validation
  Brier score.
- Do not display a percentage unless a reviewed calibration artifact is
  bundled with the app. A missing, stale, or rejected model leaves accuracy
  unavailable; never silently fall back to a third-party constant.

## Limitations

This is an expected-score calibration, not an objective measure of human skill.
Its reliability depends on the selected rating/time-control population, the
bounded chronological sample, engine version, search depth, and evaluation
stability. Recalibrate when those change.
