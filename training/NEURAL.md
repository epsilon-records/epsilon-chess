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

## Experimental policy and value search

The ordinary engine stays classical. The separate host now updates piece-square
sums from changed bitboards during both neural searches, recomputes side,
castling and en passant terms, and restores the parent accumulator by value.
The sums use f64 before clipping in f32, so rounding can differ from the
original full f32 evaluation. This is a small CPU network with eight hidden
units. It lacks Stockfish's king-relative features and optimized quantized kernels.

To train a new experimental checkpoint from the repository root, run

```sh
cd neural
cargo run --locked --release --bin selfplay -- candidate.bin 42 20 32
cargo run --locked --release --bin epsilon-neural
```

Then enter

```text
uci
setoption name PolicyFile value candidate.bin
setoption name EpsilonEvaluator value PolicyValue
isready
position startpos
go nodes 128
```

Use a regular local checkpoint file. Invalid weights or checksum failures
clear the loaded candidate and leave classical fallback active. The Mac v1
selector still selects the embedded v1 pilot. PolicyValue is UCI-only.
Use nodes for completed simulations. Depth is ignored in this mode. The
default is 128 simulations, or up to 8192 for timed or infinite requests.
All searches stop at 8192 simulations, check time and stop between visits,
and use the most visited move. Tree depth is limited to 64 plies.
Search treats non-root twofold cycles and 100 reversible halfmoves as draws.

Trainer arguments are a new output path, seed, game count (1–1000),
simulations per move (1–8192), and optionally an existing input checkpoint.
Use the printed next seed to continue. The manual neural workflow also accepts
policy_games (0 disables it, maximum 100). Checkpoints stay experimental.

The network starts with zero policy and value outputs. A legal-move softmax
includes distinct underpromotions. PUCT balances mean outcome and prior with
exploration constant 1.5. Values change sign at each ply. Training mixes 25%
seeded Dirichlet noise (alpha 1) into root priors and samples by visits.
After a game, SGD updates both heads and shared features from visit fractions
and White's final result. Only automatic game results count, with a draw
worth half. Unfinished games at 512 plies are discarded.

### Evidence needed before promotion

The v1 pilot held out four games and scored 2.654 log loss against 0.693
for a constant half prediction. That is a different checkpoint and training
method. The policy path has correctness tests only. Measure new candidates
on independent game splits with overlap removed, then use paired openings,
reversed colors, fixed resources, and report score and Elo uncertainty
against the classical engine and versioned Stockfish anchors. No candidate
is automatically installed. Deep residual networks, batched accelerator
inference and distributed replay remain open work.

## Scheduled continuation

The separate [self-play schedule](../.github/workflows/policy-selfplay.yml)
runs daily at 08:23 UTC on main. It has read-only repository access and
does not run on PRs or merges. The first run starts at seed 286368. Each
batch attempts 20 games with 32 simulations per move. The next batch takes
the last successful scheduled run's model and next seed. A failed batch
cannot advance the chain. Manual pilots never enter it.

Each successful run retains a policy-candidate archive for up to 90 days.
Its state.json records the parent run, previous and current model hashes,
source commit, seeds, simulation budget and game counts. The restore step
checks the run, archive digest and model bytes. The trainer checks the
checkpoint format. A UCI smoke test reloads the new weights before upload.
If the initial run fails or the latest successful archive expires or is
missing, inspect the history and recover a verified checkpoint before
resuming. Automatic reinitialization is disabled.

Training uses the engine's own games only. No player games leave the app.
A candidate is a research artifact, with no automatic promotion into the
Mac app, the default engine or a release. More training can reduce strength.
