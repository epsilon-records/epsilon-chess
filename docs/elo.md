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
