# Epsilon Chess

<img src="Resources/AppIcon.png" alt="Epsilon Chess app icon" width="128">

A native macOS chess game that explains its moves. The computer picks each move with a
seven-step procedure (threats, forks, pins, attacks, defense, least valuable unit,
verification), checks it with a look-ahead search, and shows in the side panel which step
decided the move and the line it expects.

Made by [Epsilon Records](https://epsilonrecords.com). macOS 14 or later.

## Download

Get the latest `EpsilonChess-<version>-macOS.zip` from
[Releases](https://github.com/epsilon-records/epsilon-chess/releases) and unzip it. The app
is not notarized yet: the first time, right-click **Epsilon Chess** and choose **Open**.

## Features

**Playing**
- Click or drag pieces to move; legal moves are shown as dots.
- Play as White or Black, untimed or with a clock: bullet, blitz, rapid and classical
  presets with increment. A flag falling loses, or draws if the opponent cannot checkmate.
- Offer a draw (the computer accepts when it stands worse, or when level after move 30),
  resign, take back (untimed games), flip the board, and ask for a hint.
- Game end by checkmate, stalemate, threefold repetition, the fifty-move rule,
  insufficient material, resignation, agreement or time.

**Explanations**
- After every computer move, the side panel walks through the seven steps and names the
  one that decided it, with the expected line and evaluation (for example "mate in 2").
- A hint runs the same procedure for your side.

**Settings** (⌘, or the gear button)
- Piece styles, all drawn in code: Classic, Diagram, Epsilon, Letters, Tokens.
- Board themes: Green, Wood, Blue, Slate, Epsilon.
- Coordinates, legal-move dots, last-move highlight, always promote to a queen, ask before
  resigning, show explanations, default time control, and the computer's thinking time.

### Shortcuts

| Action | Keys |
|---|---|
| New game as White / Black | ⌘N / ⇧⌘N |
| Take back | ⌘Z |
| Hint | ⌥⌘H |
| Offer draw | ⌥⌘D |
| Resign | ⌥⌘R |
| Flip board | ⌥⌘F |
| Settings | ⌘, |

## How the computer chooses a move

Each legal move is analysed, then the procedure runs in order:

1. **Opponent's threat.** Find every piece that can be won by exchange (static exchange evaluation).
2. **Fork.** Does the moved piece attack two or more targets that cannot all be saved?
3. **Pin and skewer.** Does a bishop, rook or queen pin a piece to a more valuable one, skewer two pieces, or attack a piece that is already pinned?
4. **Attack.** Checks, then captures, then threats.
5. **Defense.** When something is attacked: counter, capture the attacker, interpose, or move or defend the piece.
6. **Least valuable unit.** Cheaper pieces score higher when they do the same job; early queen moves are penalised.
7. **Verification.** A look-ahead search checks the result: a checks-only search for forced
   mates, then an alpha-beta search (iterative deepening, quiescence, check extensions).
   The search overrides the procedure only for a forced mate or a line at least 0.6 pawns
   better, shown as **Combination**.

## The engine

There are two engines in the repository:

| | Swift (`Sources/ChessCore`) | Rust (`engine/`) |
|---|---|---|
| Used by | the app today | UCI play, the Elo gauntlet; the app next |
| Board | 64-square array, copied per move | bitboards, make/unmake, Zobrist hashing |
| Search | alpha-beta to about depth 5–8 | the same search, about depth 8 in 1.5 s, repetition detection |
| Speed | — | perft about 44 M positions/s; search about 7 M nodes/s (one core) |

The Rust engine speaks [UCI](https://www.chessprogramming.org/UCI), so any chess GUI or
tournament manager can run it:

```sh
cd engine
cargo build --release
target/release/epsilon-engine     # uci · position startpos moves e2e4 · go movetime 1000
                                  # also: go perft 6 · bench 6 · d
```

The plan is to move the search into the app through a C interface, keeping the
explanations in Swift. Work toward feature parity with Stockfish is tracked in Linear
(*Epsilon Chess: Stockfish parity*).

### Engine strength

The **Elo gauntlet** workflow (Actions → Elo gauntlet → Run workflow) plays the engine
against Stockfish limited to fixed `UCI_Elo` levels using
[fastchess](https://github.com/Disservin/fastchess), from 64 balanced openings with colors
swapped. It fits a rating with a 95% interval and writes it to the run summary. Inputs:
levels, games per level, time control, and which engine plays (`rust` or `procedure`). About
200 games per level gives roughly ±40 Elo. Treat the figure as approximate: Stockfish
calibrated `UCI_Elo` at longer time controls.

## Development

Requirements: Xcode 16 / Swift 6 toolchain for the app, Rust stable for `engine/`.

```sh
swift run EpsilonChess                          # run the app
swift test -c release -Xswiftc -enable-testing  # rules (perft), procedure, clocks, game end
scripts/bundle-app.sh                           # build "build/Epsilon Chess.app" (ad-hoc signed)

cd engine && cargo test --release               # perft on five reference positions, hashing, search
```

In Xcode, open `Package.swift`, choose the **EpsilonChess** scheme and **My Mac**, then ⌘R.

### Repository layout

| Path | What it is |
|---|---|
| `Sources/ChessCore` | Rules (FEN, legal moves, SAN, results), exchange evaluation, the procedure engine, search, clocks |
| `Sources/EpsilonChessApp` | SwiftUI app: board, side panel, clocks, settings, piece styles |
| `Sources/EpsilonUCI` | UCI front end for the Swift procedure engine |
| `engine/` | Rust engine crate and `epsilon-engine` UCI binary |
| `Tests/ChessCoreTests` | Swift tests |
| `Resources/AppIcon.png` | App icon master, drawn by `scripts/make-icon.py` |
| `scripts/` | App bundling, icon, Elo fit, gauntlet openings |

### Continuous integration

| Workflow | When | What |
|---|---|---|
| Build and test | every push and pull request | Swift tests, UCI smoke test, app bundle artifact |
| Rust engine | changes under `engine/` | cargo tests, UCI smoke test, bench in the summary |
| Elo gauntlet | by hand; 4-game smoke test on gauntlet changes | rating against Stockfish |
| Release | tag `v*` or by hand with a version | tests, app zip, checksums, GitHub release |

To publish a release: `git tag v1.4.0 && git push origin v1.4.0`, or run **Release** from the
Actions tab.

### Contributing

Work on a branch and open a pull request; CI must pass before merging. Engine changes should
keep perft exact and should not lose Elo in the gauntlet.

## License

[GPL-3.0-or-later](LICENSE). Copyright (c) 2026 Epsilon Records LLC.

Epsilon Chess is free software: you can redistribute it and/or modify it under the terms
of the GNU General Public License as published by the Free Software Foundation, either
version 3 of the License, or (at your option) any later version.
It comes with no warranty; see the licence for details.
