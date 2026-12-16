# Epsilon Engine accuracy calibration

## Purpose

This calibration estimates expected game score from Epsilon Engine's centipawn
evaluation. It is not intended to reproduce Chess.com or Lichess percentages.
The model is fitted to actual outcomes in public rated rapid games and validated
on held-out games.

## Reproducible dataset and split

The workflow downloads a monthly standard rated-game PGN export from the
[Lichess Open Database](https://database.lichess.org/), which is published under
CC0. It filters to standard rapid games with both player ratings in the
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

## Acceptance checks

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
