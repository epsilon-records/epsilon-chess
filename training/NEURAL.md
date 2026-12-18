# Epsilon Neural v1 pilot

The separate Rust package uses Epsilon rules and a small iterative alpha-beta
search with a sparse evaluator. It starts in classical mode using the original
Epsilon searcher. The ordinary engine, FFI and Procedure path require no model. There is
no online learning, model download, third-party label or external game input.

## Try it

From the repository root, run

```sh
cargo build --manifest-path neural/Cargo.toml --locked --release --bin epsilon-neural
neural/target/release/epsilon-neural
```

Then enter

```text
uci
setoption name EpsilonEvaluator value Neural
isready
position startpos
eval
go depth 2
```

Wait for bestmove before switching back with
`setoption name EpsilonEvaluator value Classical`. A successful opt-in prints
`info string EpsilonEvaluator Neural v1`. Switching stops search. Each search starts fresh. Unknown selections or invalid embedded weights select
Classical explicitly. The host supports one PV, depth, movetime, basic clock
budgeting and stop. Neither mode consults a book. Use the ordinary engine
for classical-only audits and rated tests. The neural search has no
quiescence or transposition table and uses twofold cycle avoidance.
The network is embedded at build time from [model.bin](pilot-v1/model.bin).
To try another v1 checkpoint, rebuild with that file in a scratch checkout.

In Mac Settings → Computer, choose **Epsilon Neural v1 (experimental)** and
point the shared UCI path at this executable. The app requires confirmation
before searching and validates the move locally. A missing or incompatible
executable triggers a labeled classical fallback. Choose **Epsilon Engine**
to return to built-in play. Neural decisions show the search line without
Procedure notes. Match configuration and classical self-play lessons are
separate. No macOS binary is included.

## Reproduce

Use Python 3.10+ and Rust (see [manifest](pilot-v1/manifest.json) for the
exact pilot toolchain and revision). Choose a fresh output directory.

```sh
python3 training/neural.py /tmp/epsilon-v1 --seed 286368 --attempts 20
cmp /tmp/epsilon-v1/model.bin training/pilot-v1/model.bin
cmp /tmp/epsilon-v1/games.tsv training/pilot-v1/games.tsv
cd neural
cargo test --locked -j1
```

The manual Epsilon neural pilot workflow accepts 5–1000 attempts, checks
reference bytes for the default inputs, then runs matched depth-5 searches
with book off and a fresh process per position. It uploads logs, weights,
games and manifest. The modes use different searches, so NPS includes search differences. This is a
throughput diagnostic only. Larger runs should use CI.

## Data and interpretation

A seeded shuffle assigns first moves to folds before play. Every fifth
first-move group is held out, including all its games on later cycles. Three
more seeded legal plies diversify each opening. Independent classical
searchers play depth 2 from there. Game checks legality and termination.
Unfinished games at 512 plies are discarded. The [archive](pilot-v1/games.tsv)
records moves from startpos and terminal outcomes. Each post-opening
pre-move position receives White's final result (draw = 0.5).

The trainer's 4096-slot direct-mapped cache uses Zobrist indexing with full
piece bitboards, side, rights, raw en passant and feature version equality.
Collisions replace entries. Nothing survives a run. Clocks and repetition
remain in game adjudication and do not enter the network. Bump VERSION and
model magic together when changing features. Identical feature vectors keep
win/draw/loss counts within each fold. Remove any overlapping vectors from
training before fitting. The loss is occurrence-weighted binary cross entropy
in nats against a fixed 0.5 predictor.

The 851 sparse inputs feed eight clipped linear units and a White logit.
Eight deterministic SGD passes train both layers. Search scales the logit by
174 and flips for Black. Scores are uncalibrated. The model recomputes active
rows per evaluation without heap allocation. Incremental NNUE updates and
external EvalFile compatibility remain open.

All 20 games completed (12 White wins, one draw, seven Black wins). The
16 training games supplied 1,757 observations, the four held games 386.
There were 12 cache hits in 2,143 lookups and zero shared feature vectors.
Held loss **2.6541** was worse than **0.6931** for the baseline. A repeat on
the same toolchain produced identical game and model bytes. The reloaded
network returned legal a2a4 at depth 2. Four correlated game trajectories
provide little validation evidence. No speed, strength or Elo claim follows.
