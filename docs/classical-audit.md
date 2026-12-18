# Classical engine audit

The rated candidate is the native Rust UCI executable. In a clean checkout with Python 3.11+ and Rust, run from the repository root

```sh
python3 scripts/test_classical_audit.py
cargo test --locked --manifest-path engine/Cargo.toml
cargo build --locked --release --manifest-path engine/Cargo.toml
python3 scripts/audit_classical.py --require-clean --binary engine/target/release/epsilon-engine --evidence-out classical-audit.json
```

Keep the report with the PGNs and match settings. Compare its SHA-256 with the exact executable launched. The engine, Elo, regression and tournament workflows save this report for the candidate. A PR checkout may identify a synthetic merge commit. The dirty flag covers tracked changes at build time. Use a fresh checkout and build directory for ratings. Omit `--require-clean` for local diagnosis only.

## Decision path and review checklist

* Check the manifest, lockfile, build script, compiler flags, linked objects and bundled text data. The build script invokes Git and rustc for metadata. No Cargo dependencies or enabled features are approved.
* Check UCI options and match logs. Set `OwnBook=false` because the default permits a move from the bundled book before search. Book preparation may use Stockfish. Keep full strength and record any opening suite, limits and seeds.
* Trace the UCI search through native move generation, alpha-beta search and quiescence. Search can apply correction history, terminal scores and strength selection. The static score alone does not predict the chosen move. Searcher's optional `tb_probe` callback defaults to None. No tablebase reader is installed by this UCI build. Review any callback, probe limits, data and match policy separately before allowing it.
* Keep opponent processes, analysis tools and coaching outside candidate decisions. Inspect any new I/O, FFI, generated code, embedded resources and subprocesses. Check that the match driver supplies only game state, options and limits. Source patterns and binary declarations cannot prove the absence of delegation or concealed model data.

## Reading a static score

Send `position startpos moves e2e4` followed by `eval` for text or `evaljson` for a single JSON line. Use `flip` to reflect ranks and swap colors and turn. Use `compiler` and `audit` for build details.

Each pair holds middlegame and endgame centipawns. Subtract Black from White in each of six buckets. Count each bucket once, excluding its explanatory subterms.

* Material sums piece values. Position sums color-relative piece-square tables.
* Mobility rewards safe destinations above the typical count for each knight, bishop, rook and queen. Friendly occupancy and enemy pawn attacks exclude destinations.
* Pawns include doubled and isolated penalties, connected bonuses and passed bonuses adjusted for advance, blockage and king distances.
* Pieces include the bishop pair, open and semi-open rook files and a seventh-rank bonus when the opposing king is on its back rank or an enemy pawn shares the seventh.
* King safety counts nearby pawn shelter and charges the defender for weighted king-zone attacks when the attacker has a queen and at least two attacking pieces.

Scale the endgame sum by scale/64, truncating toward zero. Normal scale is 64, opposite bishops alone use 32 and certain pawnless advantages use 16 or 0. Blend with `(mg * phase + scaledEg * (24 - phase)) / 24`, again truncating toward zero. Remaining non-pawn pieces determine phase, capped at 24. This gives `whiteTotal`. Negate for Black to move, then add 14 cp for the mover. JSON `tempo` is signed from White's perspective. Flipping negates White's total and preserves the mover's evaluation.
