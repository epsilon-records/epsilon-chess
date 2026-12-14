# Epsilon Chess tournament operations

## Runners

Linux engine CI and tournament jobs use runners.io's GitHub Actions labels:

- `runnersio-4vcpu-ubuntu-2404` for Rust tests, UCI builds, Elo gauntlets and paired regression matches.
- GitHub-hosted `macos-15` remains in `build.yml` for SwiftUI app builds. runners.io does not offer macOS runners.

Before enabling these jobs, connect the GitHub account or organization to runners.io and grant the GitHub App access to this repository. The workflow runner labels alone do not install or authorize the service. Setup: https://www.runners.io/setup

## Workflows

### Rust engine

Runs Rust tests, a UCI smoke test, a perft assertion and a release build. It publishes the Linux x86-64 UCI executable, SHA-256 checksum and build metadata as a 30-day artifact.

### Elo gauntlet

Run **Actions → Elo gauntlet → Run workflow**. Inputs:

- `levels`: space-separated Stockfish `UCI_Elo` levels.
- `games`: even number of games per level; colors are reversed.
- `tc`: fastchess time control, in seconds plus increment.

The workflow stores PGN games and metadata as a 90-day artifact. The fitted estimate is on Stockfish's approximate `UCI_Elo` scale and must not be presented as a CCRL or TCEC rating.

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
