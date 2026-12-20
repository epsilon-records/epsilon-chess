# Epsilon Chess in a terminal

Build the standalone engine from the repository root with Rust stable.

```sh
cargo build --locked --release --manifest-path engine/Cargo.toml --bin epsilon-engine
engine/target/release/epsilon-engine --help
engine/target/release/epsilon-engine play --side black
```

The following examples assume the executable is on your PATH as `epsilon-engine`. With no arguments or with `uci`, the engine waits for UCI commands on standard input. Type `help` for the protocol commands or `quit` to exit. The Mac app is optional.

## Play

```sh
epsilon-engine play                         # play White
epsilon-engine play --side black --elo 1600
epsilon-engine play --side both --moves e4 e5
```

Type one move per line. Use algebraic notation such as `Nf3`, `O-O`, or `exd8=Q+`, or coordinates such as `g1f3` or `e7e8q`. A trailing check or mate marker is optional. Invalid moves leave the board unchanged. Uppercase pieces are White. The board faces your side by default.

| Command | Effect |
| --- | --- |
| `board`, `flip` | Redraw or rotate the view without changing the position |
| `moves`, `hint`, `eval` | List legal moves, explain a suggested move, or inspect the static evaluation |
| `status`, `fen` | Show the opening and game state, or print the current position |
| `history`, `pgn` | Print the move sequence and UCI position command, or export the game as PGN |
| `undo`, `redo` | Take back or restore one turn including the computer reply. In two-player mode each turn is one ply. |
| `claim`, `claim MOVE` | Claim a draw now or based on an intended move. The intended move stays unplayed. |
| `resign`, `new` | Resign for the side to move, or restart with the original options and opening |
| `help`, `quit` | List controls or exit. End of input also exits. |

Play is untimed. The engine responds automatically. A new move after undo discards the redo branch. The supplied opening is the starting point for undo. To resume later, keep the starting FEN and moves from `history`. FEN alone loses repetition history.

## Analyze and script

```sh
epsilon-engine board --moves e4 e5 Nf3
epsilon-engine analyze --moves e4 e5 Nf3 --depth 5
epsilon-engine bestmove --fen '6k1/5ppp/8/8/8/8/5PPP/R5K1 w - - 0 1' --depth 3
epsilon-engine status --moves f3 e5 g4 'Qh4#' --json
epsilon-engine eval --json
epsilon-engine moves --moves e2e4
epsilon-engine fen --moves 'e4 e5 Nf3'
epsilon-engine pgn --moves 'f3 e5 g4 Qh4#' > game.pgn
epsilon-engine perft 3
```

Position commands accept a canonical six-field `--fen` and an optional `--moves` sequence. Moves start at that FEN or the initial board. Pass moves separately or as a space-separated string. Enter moves without move numbers, headers or comments. PGN is export only.

`analyze` and `bestmove` use the same classical decision procedure as play. The default search targets 1.5 seconds and at most eight plies. Choose either `--depth N` (1–64 plies) or `--movetime MS` (1–600000 milliseconds). These limit search, and total runtime includes explanation work. The opening book is enabled only for play without an explicit depth or time. Optional `--elo N` (1000–2400) limits playing strength approximately. It is uncalibrated.

| Output | Meaning |
| --- | --- |
| `bestmove` | A single UCI move or `0000` for a finished game |
| `status --json` | Position, side, legal moves, history, draw claims, opening, static reading and result |
| `analyze --json` | A `state` object as above and a `decision` with UCI, SAN, reasoning steps, line and optional evaluation. A finished game has a null decision. |
| `eval --json` | Detailed static evaluation, also available as `evaljson` |
| `perft N` | Divide and total legal move paths at depth 0–10. Large depths can take a long time. |

Search scores favor the side to move when positive. Static position and material readings favor White when positive. Invalid shell commands, positions or move lists exit with code 2 and a diagnostic on standard error. Use `--version`, `compiler` and `audit` for build information. `bench` and `speedtest` are available for benchmarking.
