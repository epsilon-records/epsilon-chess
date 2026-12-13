# Epsilon Chess

<img src="Resources/AppIcon.png" alt="Epsilon Chess app icon" width="128">

A native macOS chess game (SwiftUI, macOS 14+). The computer chooses every move with the
seven-step procedure from *A Systematic Procedure for Move Selection in Chess*, and shows
which step decided it.

## Download

Get the latest `EpsilonChess-<version>-macOS.zip` from [Releases](https://github.com/natehouk/chess/releases) (macOS 14+, Apple silicon). The app is not notarized: the first time, right-click it and choose **Open**.

To publish a release, push a tag (`git tag v1.2.0 && git push origin v1.2.0`) or run the **Release** workflow from the Actions tab with a version number.

## Run it

- **Xcode:** open `Package.swift`, choose the **EpsilonChess** scheme and **My Mac**, then press ⌘R.
- **Terminal:** `swift run EpsilonChess`
- **Tests:** `swift test` (faster in release mode: `swift test -c release -Xswiftc -enable-testing`)
- **App bundle:** `scripts/bundle-app.sh` builds `build/Epsilon Chess.app` (ad-hoc signed). CI attaches it to every run as the `EpsilonChess-app` artifact.

## How the computer chooses a move

Each legal move is analysed, then the procedure runs in order:

1. **Opponent's threat.** Find every piece that can be won by exchange (static exchange evaluation).
2. **Fork.** Does the moved piece attack two or more targets that cannot all be saved?
3. **Pin and skewer.** Does a bishop, rook or queen pin a piece to a more valuable one, skewer two pieces, or attack a piece that is already pinned?
4. **Attack.** Checks, then captures, then threats.
5. **Defense.** When something is attacked: counter, capture the attacker, interpose, or move or defend the piece.
6. **Least valuable unit.** Cheaper movers score higher when they do the same job; early queen moves are penalised.
7. **Verification.** Every candidate is checked against the opponent's best reply: material it can win, forks it can play, and mate in one.

A move qualifies for steps 2–4 only if it passes verification. The best-scoring move wins,
and the side panel shows the step that produced it. With no tactic available, the engine plays
a safe developing move (centre, development, castling).

This is a one-move-deep procedure, not a search engine. It plays clean tactical chess and
explains itself. It will not see combinations longer than one move plus one reply.

## Layout

- `Sources/ChessCore`: rules (FEN, legal moves, castling, en passant, promotion, SAN, game results), static exchange evaluation, and `ProcedureEngine`.
- `Sources/EpsilonChessApp`: SwiftUI app with board, reasoning panel, hint, take-back and board flip.
- `Resources/AppIcon.png`: the 1024 px app icon master, drawn by `scripts/make-icon.py`; `bundle-app.sh` turns it into `AppIcon.icns`.
- `Tests/ChessCoreTests`: perft move-count tests against published reference values, plus procedure tests (mate in one, knight fork, least valuable unit, verification, defense).

## Shortcuts

⌘N new game as White · ⇧⌘N as Black · ⌘Z take back · ⌥⌘H hint · ⌥⌘F flip board

## Engine strength (Elo)

`epsilon-uci` is the engine with a [UCI](https://www.chessprogramming.org/UCI) front end, so it can play other engines:

```sh
swift build -c release --product epsilon-uci
.build/release/epsilon-uci   # then: uci, position startpos, go movetime 1000
```

The **Elo gauntlet** workflow (Actions tab → Elo gauntlet → Run workflow) plays it against Stockfish limited to fixed `UCI_Elo` levels with [fastchess](https://github.com/Disservin/fastchess), from 64 balanced openings with colors swapped, and writes the fitted rating with a 95% interval to the run summary. About 200 games per level gives roughly ±40. Treat the number as approximate: Stockfish calibrated `UCI_Elo` at longer time controls.

## Rust engine

`engine/` is the engine rewritten in Rust: bitboard move generation with make/unmake, Zobrist hashing with repetition detection, and the same alpha-beta search and evaluation as the Swift engine, behind a UCI front end.

```sh
cd engine
cargo test --release            # perft on five reference positions, hashing, search
cargo run --release             # UCI; also: go perft 6, bench 6, d
```

The app still uses the Swift engine; it will call the Rust search through a C interface next. The Elo gauntlet plays the Rust engine by default (`engine: procedure` plays the Swift one).

