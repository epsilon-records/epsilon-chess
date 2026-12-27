# Epsilon Chess

[![Netlify Status](https://api.netlify.com/api/v1/badges/b7143ffd-0af7-493e-bb89-70e981f0c836/deploy-status)](https://app.netlify.com/projects/epsilon-chess/deploys) [![Build and test](https://github.com/epsilon-records/epsilon-chess/actions/workflows/build.yml/badge.svg?branch=main)](https://github.com/epsilon-records/epsilon-chess/actions/workflows/build.yml) [![Latest release](https://img.shields.io/github/v/release/epsilon-records/epsilon-chess)](https://github.com/epsilon-records/epsilon-chess/releases/latest) [![License: GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-blue)](LICENSE)

<img src="Resources/AppIcon.png" alt="Epsilon Chess app icon" width="128">

A native macOS chess game that explains its moves. The computer chooses each move with a
look-ahead search and explains it with a seven-step procedure (threats, forks, pins,
attacks, defense, least valuable unit, verification): the side panel shows which step
decided the move, the line it expects, and where the search overruled the procedure.

[epsilonchess.org](https://epsilonchess.org) · Made by [Epsilon Records](https://epsilonrecords.com). macOS 14 or later.

## Download

[Releases](https://github.com/epsilon-records/epsilon-chess/releases) provides the standalone
macOS and Linux engines. Earlier releases may include a Mac app ZIP. New ad hoc
app builds are for CI inspection only pending signing and notarization.

## Screenshots

**macOS**

![Epsilon Chess on macOS](docs/screenshots/macos-main.png)

## Desktop experience

Epsilon Chess opens in **SwiftUI**. Follow Move History on the left, play on
the center board and inspect Engine Reasoning on the right. **Your move**
appears in large type above the board when it is your turn.

Open the app normally after upgrading. The same saved game, library,
annotations, clocks and preferences remain available. A second launch
activates the existing window to protect the game in progress.

### Running matches with the window closed

On Mac, close the board with the red close button or ⌘W. Computer vs Computer continues while your Mac is awake. For an external Engine Tournament, choose **Run in Background** first. Reopen Game → Engine Tournament to see its log and PGN.

Click the checkerboard in the menu bar and choose **Show Epsilon Chess** to return to the same board. If you enabled a pause between games, choose **Start Next Game** from that menu to continue. **Quit Epsilon Chess** (or ⌘Q) exits the app and stops active play.

## Game controls

- **Board perspective** Choose Classic 2D (default) or 3D from View → Board Perspective. Drag to orbit and scroll or pinch to zoom in 3D. Both previous 3D selections reopen with the Cinematic camera.
- **Move History** Click a move to jump to it. On Mac, click the heading or a move to focus history, then press ← or → to step one ply. Command-arrow also steps through moves. Command-Option-arrow jumps to the start or end.
- **Analysis board** In Game Analysis on Mac the board is read-only. Click it or press Tab to focus it, use the arrow keys to inspect squares and press **[** or **]** to step through moves. VoiceOver can read all 64 squares and use the Previous ply and Next ply actions. Escape closes the analysis.
- **Full screen:** native macOS full screen plus the Control-Command-F shortcut.
- **Premoves** With premoves enabled, Shift-right-click your piece and then Shift-right-click its destination while the computer thinks.
- **Captures** The two centered groups above the board follow the displayed ply. Only the side ahead shows a bonus such as +2, calculated from captured pawns (1), knights and bishops (3), rooks (5) and queens (9).
- **Undo and redo** Press ⌘Z to take back a move and ⇧⌘Z to play it again. Against the computer, one Undo removes its reply and your move, stops any search and returns to your turn. In a timed game both clocks go back too. If your clock expires against the computer, choose **Undo & Reset Clock** to take back the turn and reset your clock to the game’s starting time. While you edit text, the same keys change the text. They never change board annotations. Turn this off with **Allow takebacks** in Settings → Game. [Full rules](docs/roadmap/features/takeback-settings.md)
- **Board annotations** Right-click a square to highlight it or right-drag between squares to draw an arrow. Repeat to remove the mark. With the board focused, use the arrow keys to navigate, press **A** at each endpoint for an arrow, **H** to highlight, **N** to edit a position note or **U** to undo the last arrow or highlight change in this game. **Shift-A** clears only the arrows, **Shift-H** clears only the highlights and **C** clears both. Clearing keeps the note. On Mac a small toolbar above the board offers the same commands once a position has marks. VoiceOver offers the same actions. Control-click a square, or choose Game → Annotate for the keyboard square, to see every action. Press Escape or release off the board to cancel an annotation drag.
- **Move animation** The board animates committed moves on flat and 3D boards. Turn on Reduce Motion in macOS Accessibility settings for instant moves.
- **Engine playing styles:** choose Balanced, Tactical, Positional, or Beginner-friendly for Epsilon Engine. These are qualitative behavior presets, not Elo ratings or strength guarantees.
- **Premoves:** while the engine is thinking, tap one of your pieces and its intended destination. The queued move plays automatically if it is legal after the engine replies; queued premoves can be cancelled.
- **Confirm move:** enable in Settings → Game to stage each move for confirmation before it is committed.
- **Board editor** — Choose Game → Board Editor to edit a copy of the displayed position. Select a tool, then click a square or use the arrow keys and Return. Delete removes a piece. Analyze keeps the active game and its clock running. Play asks before replacing it. The editor checks position consistency without proving the full move history.
- **Draw offers** In casual games Epsilon offers or accepts on an [exact tablebase draw](docs/draw-offers.md). The built-in table covers king and bishop versus king and knight. All draw checks run offline. Other endings follow the normal draw rules.
- **Move feedback** The game window shows captures by side, a [move quality legend](docs/move-quality.md) and recorded engine reasoning. Choose [spoken commentary or captions](docs/AI_COMMENTARY.md) in Game → Commentary. [Ask the GM](docs/ask-the-gm.md) explains positions offline.

## Features

**Playing**
- Click or drag pieces to move. Enable legal targets in Settings → Appearance.
- Play as White or Black, untimed or with a clock: bullet, blitz, rapid and classical
  presets with increment. A flag falling loses, or draws if the opponent cannot checkmate.
- Offer a draw (the computer accepts when it stands worse, or when level after move 30),
  resign, undo and redo moves in casual games, flip the board, and ask for a hint.
- Share a read-only replay link or a single-position link from File → Share. Recipients can step through the PGN without an account; links contain only chess data in the URL fragment, not account or profile information.
- On Mac, use Edit → Copy PGN or Paste PGN to transfer a single game’s main line. Use File → Open PGN (⌘O) or Save PGN (⌘S) for `.pgn` files. For a position, use Edit → Copy FEN, then File → Load FEN Position and paste into the field with ⌘V. File → Game Library keeps every completed game and engine game until you delete it. See [library storage and recovery](docs/game-library.md).
- PGN import retains main-line comments, annotation glyphs and the recorded score. A finished score closes the game without assuming a resignation or draw agreement. Epsilon writes an `EpsilonAdjudication` tag for known resignations, agreed draws and clock results. Alternative lines are skipped.
- The computer opens from a book of sound theory (can be turned off in Settings), and the move list names the opening being played, with its ECO code.
- On Mac, use **Game → Claim Draw** or the toolbar on your turn in a local game.
  Claim threefold repetition or fifty moves in the current position, or select a
  qualifying intended move before playing it. The claim ends the game without
  adding that move. You can also keep playing.
- Fivefold repetition and seventy-five moves without a pawn move or capture end
  the game automatically. Checkmate takes priority. Stalemate, insufficient
  material, resignation, agreement and time also end games.

**Explanations**
- After every computer move, the Engine Reasoning pane walks through the seven steps and names the
  one that decided it, with the expected line and evaluation (for example "mate in 2").
- On Mac, Engine Reasoning always uses the computer’s side, even when you flip
  the board or step through history. Positive numbers favor that side. Position and material are static centipawn
  estimates. Search scores are in pawns or moves to mate. An attacked piece may be defended.
- **Expected line** shows the moves the computer anticipated when it chose its move.
  The actual game may differ. **Hint line** starts from the current position.

**Settings**
- Piece styles, all drawn in code: Classic, Diagram, Epsilon, Letters, Tokens.
- Board themes: Green, Wood, Blue, Slate, Epsilon.
- Coordinates, legal-move dots, last-move highlight, always promote to a queen, ask before
  resigning, show explanations, default time control, and the computer's thinking time.

### Menus and shortcuts

| Menu | Commands |
|---|---|
| Epsilon Chess | Settings (⌘,) |
| File | New Game as White (⌘N), New Game as Black (⇧⌘N), New Two-Player Game, Open PGN (⌘O), Load FEN Position, Game Library, Save PGN (⌘S), Save FEN, Share |
| Edit | Undo Move (⌘Z), Redo Move (⇧⌘Z), Copy PGN (⌥⌘C), Paste PGN, Copy FEN (⇧⌘C) |
| View | Flip Board (⌥⌘F), Board Perspective, Full Screen |
| Game | Computer vs Computer, Board Editor, Time Control, Claim Draw, Offer Draw, Resign (⌥⌘R), Stop Match, Starting Position (⌥⌘←), Previous Move (⌘←), Next Move (⌘→), Latest Position (⌥⌘→), Resume Live Game, Compare Engines, Chess Practice, Engine Tournament, Engine Gallery |
| Analysis | Hint (⇧⌘H), Analyze Game (⇧⌘A), Opening Explorer, Repertoire |
| Help | Epsilon Chess Help |

New Game and Promote to Main Line ask before replacing a game in progress. Finish or cancel pending moves and stop any engine match before replacing a game. Game shortcuts pause while editing a position note.

## How the computer chooses a move

With explanations enabled, **Position** sits above the Procedure notes and follows
the displayed board, including when you select an earlier move in Game Analysis.
It describes the board now. The seven steps below explain a move from its starting
position. Finished games keep their result in place of a new positional assessment.

- **Material** counts the pieces using Epsilon’s values for this phase of the game.
- **Position** combines piece placement, mobility, pawn structure, rook and bishop
  bonuses and king safety. It highlights the largest factor favoring the side with
  the edge and gives a board example. Mobility counts attacked squares after excluding
  friendly pieces and enemy pawn attacks. Pinned pieces can still attack squares.
- Both figures use White minus Black in centipawns (100 cp = one pawn unit).
  Each blends the existing middlegame and endgame terms by material phase and
  truncates to whole cp before draw scaling and the side-to-move bonus.
- **Search** looks ahead. Numeric line scores are in pawns from the starting
  mover’s perspective, so a positive score on Black’s line favors Black.
  A forced mate is shown separately. The two static figures cannot predict
  the searched score.

For example, load `4k3/6pp/2P5/8/8/8/8/4K3 w - - 0 1`. White’s passed pawn
on c6 gives White the positional edge (+72 cp) while Black has an extra pawn
(material −115 cp). The edge describes only the positional terms.

Each legal move is analysed, then the procedure runs in order:

1. **Opponent's threat.** Find every piece that can be won by exchange (static exchange evaluation).
2. **Fork.** Does the moved piece attack two or more targets that cannot all be saved?
3. **Pin and skewer.** Does a bishop, rook or queen pin a piece to a more valuable one, skewer two pieces, or attack a piece that is already pinned?
4. **Attack.** Checks, then captures, then threats.
5. **Defense.** When something is attacked: counter, capture the attacker, interpose, or move or defend the piece.
6. **Least valuable unit.** Cheaper pieces score higher when they do the same job; early queen moves are penalised.
7. **Verification.** A look-ahead search checks the result: a checks-only search for forced
   mates, then an alpha-beta search (iterative deepening, quiescence, check extensions).

The search plays the move. When it disagrees with the procedure, step 7 says so and compares
the two: "The procedure's first choice was Bxe6 (-1.9); the search prefers f5 (-1.2)." Moves
that win clearly more by force are labelled **Combination**.

## Epsilon Engine

The **Epsilon Engine** is the chess engine powering Epsilon Chess. It is written in Rust (`engine/`): the rules, the seven-step procedure and
its explanations, the look-ahead search and the game record. The SwiftUI app uses the Swift game model to call the engine through its C interface (`engine/include/epsilon_engine.h`), so the
app, the UCI program and the Elo gauntlet all play the same code.

- Bitboard move generation with make/unmake and Zobrist hashing; perft about 44 M positions/s.
- Principal-variation search with iterative deepening and aspiration windows. Pruning and
  reductions: transposition table, null move, reverse futility, razoring, ProbCut, futility,
  late-move pruning, SEE pruning, late-move reductions and internal iterative reductions.
  Check and singular extensions.
- Move ordering by the table's move, captures (most valuable victim, capture history),
  killers, counter-moves and quiet-move histories (butterfly and continuation); a
  pawn-structure correction history adjusts the static evaluation.
- Hand-written evaluation, tapered from middlegame to endgame: material, piece-square terms,
  mobility, pawn structure, bishop pair, rooks on open files and the seventh rank, king
  shelter and attacks, drawish-ending scaling. No neural network.
- Several threads share a lock-free transposition table (lazy SMP).

### Command line

Play a game, get an explained move or export a game directly from the terminal.

```sh
cargo build --locked --release --manifest-path engine/Cargo.toml --bin epsilon-engine
engine/target/release/epsilon-engine play
engine/target/release/epsilon-engine analyze --moves e4 e5 Nf3 --depth 5
engine/target/release/epsilon-engine status --moves d4 d5 --json
```

See the [CLI guide](docs/cli.md) for two-player games, FEN, PGN, draw claims, search settings and scripting.
See the [REST API guide](docs/api.md), [OpenAPI contract](api/openapi.yaml) and `api/openapi.json` for the stateless HTTP/JSON API v1 (`epsilon-api`).

### UCI protocol

The engine also speaks [UCI](https://www.chessprogramming.org/UCI), so any chess GUI or
tournament manager can run it.

| | |
|---|---|
| Options | `Threads`, `Hash`, `Clear Hash`, `Ponder`, `MultiPV`, `Skill Level`, `UCI_LimitStrength`, `UCI_Elo`, `UCI_ShowWDL`, `Move Overhead`, `nodestime`, `OwnBook`, `Debug Log File`, `NumaPolicy` (accepted; threads are not bound to nodes) |
| `go` | `wtime` `btime` `winc` `binc` `movestogo` `depth` `nodes` `mate` `movetime` `infinite` `ponder` `searchmoves`; `stop`, `ponderhit` |
| Output | `info depth seldepth multipv score cp/mate [lowerbound/upperbound] [wdl] nodes nps hashfull tbhits time pv`, `currmove` after 3 s, `bestmove … ponder …` |
| Developer | `bench [hash threads depth]`, `speedtest [threads seconds]`, `perft N`, `go perft N`, `d`, `eval`, `flip`, `compiler`, `export_net` |

In UCI the search plays with the whole time budget; the app and the `analyze` command provide the seven-step explanations. With `OwnBook` on (the default), opening moves come from the book.

```sh
cd engine
cargo build --release
target/release/epsilon-engine     # uci · position startpos moves e2e4 · go movetime 1000
                                  # also: go perft 6 · bench · d · eval
```

Work toward feature parity with Stockfish is tracked in Linear
(*Epsilon Chess: Stockfish parity*).

### Standalone engine for other chess GUIs

Every GitHub Release also publishes the Epsilon Engine as a standalone UCI executable:

- `epsilon-engine-macos-universal` runs natively on Apple silicon and Intel Macs.
- `epsilon-engine-linux-x86_64` runs on 64-bit Linux.

In a UCI-compatible GUI such as En Croissant, add a custom engine and select the downloaded
executable as its program. On macOS, make it executable if needed with
`chmod +x epsilon-engine-macos-universal`. The release includes SHA-256 checksums.
The executable is independent of the Epsilon Chess GUI and uses the same Rust engine core.

### Engine strength

The **Elo gauntlet** workflow (Actions → Elo gauntlet → Run workflow) plays the engine
against Stockfish limited to fixed `UCI_Elo` levels using
[fastchess](https://github.com/Disservin/fastchess), using the 64-entry opening suite with colors
swapped. Scheduled runs request 100 games per setting at 2000, 2300, 2500, 2700,
2850 and 3000. The summary reports W/D/L and screens for a nominal fit.
See the [paired baseline protocol](docs/elo.md) for limitations and calibration requirements.

## Development

Requirements: Xcode 16 / Swift 6 toolchain for the app, Rust stable for `engine/`.

```sh
scripts/build-engine.sh                         # build the Rust engine as Frameworks/EpsilonEngine.xcframework
swift run EpsilonChess                          # default Mac UI
swift test -c release -Xswiftc -enable-testing  # the app's bridge to the engine, clocks
scripts/bundle-app.sh                           # build "build/Epsilon Chess.app" (ad-hoc signed)

cd engine && cargo test --release               # perft, hashing, search, procedure, game rules
```

The packaging script builds both Intel and Apple silicon slices, then verifies the host and engine in the extracted ZIP. See the [Mac distribution checklist](scripts/mac-distribution/README.md).

Rebuild with `scripts/build-engine.sh` after engine changes. In Xcode, open `Package.swift`, choose the **EpsilonChess** scheme and **My Mac**, then ⌘R.

### Repository layout

| Path | What it is |
|---|---|
| `Sources/ChessCore` | Swift wrappers over the engine (positions, games, decisions) and time controls |
| `Sources/EpsilonChessApp` | Native game model, accessory panels and SwiftUI interface |
| `engine/` | The engine (Rust): rules, procedure, search, game record, C interface, `epsilon-engine` UCI binary |
| `Tests/ChessCoreTests` | Swift tests of the engine bridge and clocks |
| `Resources/AppIcon.png` | Green chessboard app icon master (1024×1024 transparent PNG), packaged by `scripts/bundle-app.sh` |
| `scripts/` | App bundling, icon, Elo fit, gauntlet openings |

### Continuous integration

| Workflow | When | What |
|---|---|---|
| Build and test | merge into main or manual | Mac app, UCI engines, release checks and applicable site checks |
| Mistake Replay | daily 00:13 UTC or manual | training and neural pilot tests |
| Nightly regression tests | daily 01:41 UTC or manual | Rust, Swift, Stockfish, UI and recovery tests |
| Elo gauntlet | daily 02:17 UTC or manual | Stockfish setting diagnostic with fastchess |
| Engine tournament | manual | configurable Stockfish head-to-head tournament |
| Strength regression | daily 05:37 UTC or manual | paired candidate-versus-baseline match |
| Release | manual only | publish verified artifacts from the exact main merge |

Linux engine CI and tournament workflows use GitHub-hosted `ubuntu-24.04` runners. The desktop build uses GitHub-hosted macOS.

See [docs/TOURNAMENTS.md](docs/TOURNAMENTS.md) for runner setup, workflows, artifacts and tournament operations, and [docs/BENCHMARKING.md](docs/BENCHMARKING.md) for rating interpretation and regression policy.

### Publishing a release

Every PR merge into main runs [Build and test](.github/workflows/build.yml) on hosted runners. A successful first attempt supplies both standalone engines for that exact commit. The [Release workflow](.github/workflows/release.yml) only publishes those verified artifacts. It never builds, restores a cache or publishes on push.

1. Merge the reviewed stable version in `engine/Cargo.toml`, both lockfiles and `docs/releases/vX.Y.Z.md`. Finish all intended merges and hold main steady. Wait for checks on the final main SHA, including both release archives in its successful push run.
2. Check remote tags, drafts and published releases. A previous reservation consumes the version, including a legacy `vX.Y.Z+build.<sha>` name. Historical 1.x versions remain reserved.
3. With authorization, choose **Actions → Release → Run workflow**, ref **main**. Enter `version` as `X.Y.Z` without a v and `sha` as the full current 40-character main commit. Confirming authorizes publication as latest. Never rerun a publisher.
4. Verify the published tag, release notes, both standalone engines and `SHA256SUMS.txt`. Keep website app links on the last published Mac app until a distribution build is approved.

See [CI, rollout and recovery](docs/ci-release.md) for schedules, screenshot artifacts, repository settings and failed runs.

### Contributing

Test on a branch and open a pull request for review. Automatic builds run after merge. Engine changes should
keep perft exact and should not lose Elo in the gauntlet.

## License

[GPL-3.0-or-later](LICENSE). Copyright (c) 2026 Epsilon Records LLC.

Epsilon Chess is free software: you can redistribute it and/or modify it under the terms
of the GNU General Public License as published by the Free Software Foundation, either
version 3 of the License, or (at your option) any later version.
It comes with no warranty; see the licence for details.

The opening names and book lines come from the [Lichess chess-openings database](https://github.com/lichess-org/chess-openings) (CC0 1.0, public domain). `scripts/make-book.py` rebuilds `engine/data/` from it.

### Chess Practice on Mac

Choose **Game → Chess Practice…** outside a timed or competitive game, with no pending moves or engine work. Choose one of six tactics or four endgames. Select a piece and its destination, then choose a promotion when prompted. Use **Show hint** for the next step.

Each exercise follows one teaching line. Epsilon validates the position and every move, including scripted replies. A legal alternative outside the line counts as a retry even if it also wins. Illegal clicks do not affect accuracy. The lesson explains the idea after you solve it.

Closing the sheet saves your place on this Mac automatically. Switching lessons keeps a separate position and score for each one. **Practice again** resets only the completed lesson. Practice leaves your game and library untouched.

### Compare engines on Mac

Choose **Game → Compare Engines…** in an idle, untimed, noncompetitive game.
Select two trusted local UCI programs and click **Compare** to see their moves,
White-relative scores, optional win/draw/loss estimates and repeatability.
See [comparison limits and engine permissions](docs/engine-consensus.md).
