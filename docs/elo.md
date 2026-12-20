# Standard chess measurement

## Current gauntlet

Download the games artifact and run `python3 scripts/elo_fit.py games/*.pgn`
with metadata.json next to the PGNs. Use a fresh directory per run. Older
artifacts without advertised limits yield counts only. Attribute run
[50117724939](https://github.com/epsilon-records/epsilon-chess/actions/runs/50117724939)
to b8de2ebc. It supplies preliminary evidence only.

The shared runner records the requested settings after checking the actual
binary's UCI range. PGN names identify the settings played. Neither proves
the effective strength. The diagnostic uses logistic scores (draws count
half), a half-point grid and a 1.92 log-likelihood drop. Its approximate
95% interval assumes independent games and fixed opponent values. Color
counts alone cannot verify pairs. A nominal fit cannot establish a milestone.
Retain raw results even when the fit is withheld. Add weaker or stronger
opponents after sweeps and increase coverage when the interval extends
outside the tested range.

## Automatic anchor selection

After each gauntlet, the summary and `next-anchors.json` in the games artifact
record five settings for the next run. The pool centers on the nominal score
fit rounded to 25 points. Spacing starts at 100 and increases in steps of
25 to cover the approximate 95% interval with a margin. An unbracketed fit
can guide sampling but remains unpublished. A sweep shifts the window toward
stronger or weaker opponents. Stockfish’s advertised limits take precedence,
so a boundary sweep cannot establish strength past those limits.

Scheduled and manual runs on main share a queue. Leave **levels** blank for
automatic selection. Explicit levels override the current run and its results
can inform future runs. The workflow checks up to ten recent successful main
gauntlets for the latest usable artifact at the same time control, matching
the recorded commit to the run. Older artifacts can be replayed from PGNs.
Incomplete games, uneven colors and all draws supply no new recommendation.
If history is unavailable, the starting pool is 2550, 2700, 2800, 2900 and
3000, adjusted to the installed opponent’s range. No repository write or
additional build is needed. This tunes sampling, not the rating scale.

## Proposed classical baseline for EPSILON-360

Before scoring, freeze a dated CCRL 40/15 standard-chess list snapshot and
its exact engine entries, thread counts, ratings and uncertainty sources.
Include a fixed Stockfish 11 build and weaker classical references on both
sides of Epsilon. Match the list's normalized timing and conditions or keep
the experiment on a separate local scale. Weekly 10+0.1 runs cannot supply
this calibration. Hosted CPUs, stable Rust and distro packages can change.
Recording them aids audit but a baseline must pin the toolchain, binaries,
CPU class, concurrency, threads, hash, book and tablebase policy.

1. Preregister sample size, opening suite and order, stopping rule and
   independent confirmation set. Play each position twice with colors
   reversed per matchup. Archive PGNs, manifests, build flags and checksums.
   Verify starting positions and colors by round. Investigate crashes and
   missing games before rerunning affected pairs under the frozen rules.
2. Include reference versus reference games. Require a connected comparison
   graph, informative overlap near each engine and finite fits. Expand the
   pool when separated or extrapolating. Never assign a rating to a UCI
   setting or transfer a self-play gain to the list.
3. Fit logistic rating differences jointly with reference ratings constrained
   by the frozen list. Bootstrap opening IDs across matchups, retaining both
   colors and all repeats together. In each replicate draw the reference
   vector from its documented joint uncertainty model and refit. Publish
   W/D/L, pair counts, seed, code, failed fits and 2.5/97.5 percentiles.
   Withhold calibration if uncertainties or dependencies cannot be justified
   or fits are unstable. Require the lower bound to clear the target and
   repeat independently before claiming it.

The reference pool, pair validation and bootstrap remain future work.
