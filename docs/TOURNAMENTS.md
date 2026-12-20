# Epsilon Chess tournament operations

## Runners

Linux engine CI and tournament jobs use GitHub-hosted `ubuntu-24.04` runners. The SwiftUI app build continues to use GitHub-hosted `macos-15` runners in `build.yml`. No external runner service or GitHub App installation is required.

## Workflows

### Rust engine

Runs Rust tests, a UCI smoke test, a perft assertion and a release build. It publishes the Linux x86-64 UCI executable, SHA-256 checksum and build metadata as a 30-day artifact.

### Elo gauntlet

[Elo gauntlet](../.github/workflows/elo.yml) runs a short paired sample on relevant PRs. Engine and harness pushes to main and the nightly schedule run the full gauntlet. Use **Actions → Elo gauntlet → Run workflow** to choose anchors, games per level and time control. The workflow defines the current defaults and checks the installed Stockfish bounds before play.

The inputs remain configurable. The workflow stores PGN games and metadata as a 90-day artifact. The fitted estimate is on Stockfish's approximate `UCI_Elo` scale and must not be presented as a CCRL or TCEC rating. If Epsilon scores 95% or more against the strongest anchor, add stronger opponents and rerun; the estimate is not well bracketed at the top.

The fitter's likelihood-ratio interval assumes independent games. Paired games sharing openings can be correlated, so treat the interval as approximate and potentially optimistic.

### One-off tournament

Run **Actions → Engine tournament → Run workflow** to play one Stockfish strength level with custom game count, time control, hash allocation and concurrency.

### Strength regression

Pull requests that change the Rust engine run a paired match between the pull-request build and the base-branch build. The report is advisory: a small sample can identify large regressions, but it cannot prove that a small Elo change is real. Inspect PGN and rerun with a larger sample before rejecting an engine change on strength grounds.

## Reproducibility

Each tournament must retain:

- Engine commit and binary checksum.
- Opponent name/version and options.
- fastchess version.
- CPU architecture and runner size.
- Time control, hash, concurrency and opening suite.
- PGN and generated report.

For meaningful release-to-release comparisons, keep the runner class, opponent build, time control, hash, concurrency and opening suite constant. Do not compare raw Elo values from different time controls as if they were one universal rating.

## External rating lists

Internal benchmark ratings are not official ratings. Contact CCRL before submitting an engine and follow its current testing requirements. Treat TCEC as a later target after Linux UCI stability and sustained long-time-control testing have been demonstrated.
