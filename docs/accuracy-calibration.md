# Epsilon Engine accuracy calibration

## Purpose

This calibration estimates expected game score from Epsilon Engine's centipawn
evaluation. It is not intended to reproduce Chess.com or Lichess percentages.
The model is fitted to actual outcomes in public rated rapid games and validated
on held-out games.

## Reproducible dataset and split

The workflow downloads the complete January 2016 standard rated-game PGN
export from the [Lichess Open Database](https://database.lichess.org/), which
is published under CC0. The archive is much smaller than recent monthly exports, which are tens of
gigabytes compressed. The script scans a deterministic prefix of up to
1,000,000 games, then uses reservoir sampling among eligible rapid games in
that prefix; this bounded scan is recorded as a limitation of the calibration. It filters to standard rapid games with both player ratings in the
configured range. A deterministic reservoir sample is selected using a fixed
seed. A fixed number of positions is sampled from each game.

Each sampled position is evaluated by the release build of Epsilon Engine at a
fixed search depth. The target is the eventual game score (win = 1, draw = 0.5,
loss = 0) from the position's side-to-move perspective. A one-parameter
logistic curve is fitted:

`expectedScore(cp) = 1 / (1 + exp(-k * clamp(cp, -1000, 1000)))`

The slope `k` is fitted by minimizing binary cross-entropy with the fractional
draw target. The split is by game ID (80% training / 20% validation), so
positions from one game cannot leak across both sets.

## Game-level accuracy definition

For a move, let `before` be the calibrated expected score for the mover at
the position before the move, and let `after` be the mover's calibrated
expected score after the move (the complement of the opponent-to-move
expected score in the resulting position):

`moveRetention = 100 * min(1, expectedAfterForMover / expectedBeforeForMover)`

where `expectedBeforeForMover = sigmoid(k * cpBefore)` and
`expectedAfterForMover = sigmoid(-k * cpAfterForOpponent)`. Evaluations are
in centipawns and from the side-to-move perspective. The game estimate is the harmonic mean of rated move-retention values. Missing
or non-numeric evaluations are omitted; if no moves can be rated, no accuracy
score is shown. Improvements are capped at 100. This is an Epsilon-specific
expected-score-retention metric; it must not be described as a Lichess or
Chess.com score.

## Acceptance checks

- Calibration depth must match the app's game-review depth (currently 4).
- At least 500 training positions and 100 validation positions.
- Validation Brier score must beat a constant predictor fitted to the training
  set.
- The artifact records the source archive name and SHA-256, engine depth,
  sample sizes, seed, rating range, time-control filter, fitted parameter,
  train log loss, validation log loss, and validation Brier score.
- Do not display a game accuracy percentage unless a reviewed calibration
  artifact is bundled with the app. Missing or stale calibration must leave the
  score unavailable, never fall back silently to a third-party constant.

## Limitations

This is an expected-score calibration, not an objective measure of human skill.
Its reliability depends on the selected rating/time-control population, engine
version, search depth, and evaluation stability. Recalibrate when those change.
The game-level accuracy aggregation must be documented separately and tested
against the calibrated expected-score outputs before it is exposed in the UI.
