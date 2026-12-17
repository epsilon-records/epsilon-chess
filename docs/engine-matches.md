# Engine-versus-engine match harness

This first stage of issue #127 adds a reproducible **command-line** match runner. It does **not** yet add the in-app match UI.

Install `cutechess-cli` separately and build Epsilon Engine:

```sh
cd engine && cargo build --release --locked && cd ..
python3 scripts/engine_match.py \
  --engine engine/target/release/epsilon-engine \
  --opponent /absolute/path/to/other-uci-engine \
  --pairs 10 --time-control '40/60+0.5' \
  --output match-results/epsilon-vs-opponent
```

Each pair consists of two games with colors reversed. The runner configures UCI, disables Epsilon's internal opening book, sets the same threads/hash/time control for both engines, and writes `games.pgn`, `match.log`, and `metadata.json` (including binary hashes). It does not claim that a match result is a calibrated Elo rating.

Use `--dry-run` to inspect the command and metadata before starting a match. Keep the output directory unique for each experiment; rerunning into the same directory overwrites files. Stop with Ctrl-C to terminate the tournament controller.

**Limitations:** This uses the installed Cute Chess version's UCI adjudication and PGN output; it does not yet support opening-book suites, engine-specific UCI options, GUI controls, in-app result browsing, or an automated regression test against a real engine. Those remain in #127. Do not mark the issue complete until the full app workflow and tests are implemented.
