# Epsilon Chess replacement specification

**Reference** — epsilon-records/epsilon-chess, origin/main at `0a7d442bc8662cc8d9553499e7519ecb28e0c4e1`, engine package 0.2.0, engine Git tree `ebc57f3ebd7d9a9fc95396642a9fe2dff560082c`. This is a source snapshot, independent of which binary is latest on GitHub. Paths below refer to that tree. Use implementation and executable fixtures to resolve conflicts with screenshots, marketing or roadmap text.

Build an offline, explainable standard chess game for macOS 14+, a reusable engine and a standalone UCI program. Keep one authority for legal moves and results. Match legal sets, transitions, persisted data, protocols, evidence and user controls. Wall time, search node counts, prose and the winner of a time-limited search can vary. Preserve the native search even when no third-party executable or network exists. Stockfish is an optional opponent and benchmark anchor. See [project decisions](AGENTS.md), [package](Package.swift) and [engine manifest](engine/Cargo.toml).

## Scope and dependencies

* Implement in dependency order. Start with board, move generation, history and perft. Add evaluation, book, search, explanation and quality. Expose a C static library and separate console executable. Build immutable Swift position views, replayable game records, clocks and interchange in ChessCore. Put async orchestration, storage and presentation in EpsilonChessApp. Keep the public site, tooling and trainer independent.
* Local play, review, coaching, sounds, library, export, generating share links and self-play require no account, remote inference or server. The app launches with competitive mode false. There is no shipped matchmaking, account sync, hosted engine service, MCP transport or web client in these targets. Do not invent API routes, API keys, remote state or authentication. A sibling online implementation owns browser play at `play.epsilonchess.org`, including any replay reader. A sibling MCP adapter would need its own tool schemas, permissions and transport. Exchange FEN, PGN, UCI or the documented local ABI where explicitly agreed. Verify siblings independently.
* **Pending work** — Position is outside this baseline's verified delivery. No new Position integration, new editor workflow or migration is assumed. The existing Swift Position value, Load FEN text sheet, position links and analysis remain required. Obtain accepted revisions, interfaces, assets and compatibility tests before adding that workstream. Treat [roadmap proposals](docs/roadmap/features) separately. Mobile is deferred despite iOS declarations, screenshots and project.yml.
* Preserve [GPL-3.0-or-later](LICENSE), Epsilon Records LLC copyright and corresponding source with distributions. Reuse the checked-in CC0 Lichess chess-openings derivatives [book](engine/data/book.txt) and [ECO names](engine/data/openings.tsv). Rebuilding via scripts/make-book.py requires the upstream data. Keep the exact snapshot for parity. Use [icon master](Resources/AppIcon.png), native drawing, system fonts, SceneKit geometry and locally synthesized sound cues (PieceView.swift, SceneKitBoardView.swift, ChessSoundEffects.swift). Preserve separate licenses and provenance for external engines, networks, datasets and tools. They are user or CI supplied.

## Rules and state

See [board](engine/src/board.rs), [rules](engine/src/rules.rs), [game](engine/src/game.rs) and [adversarial fixtures](engine/tests/adversarial.rs).

Use 64 squares indexed file + 8 × rank from a1=0 to h8=63. White advances +8. Colors white=0, black=1. Use pawn, knight, bishop, rook, queen, king in this order for each color. Track placement, side, four castling rights, en passant target, halfmove clock, fullmove number and position history. Start at

```text
rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1
```

Read whitespace-separated FEN with at least four fields. Expand eight slash-separated ranks 8 to 1 to eight files each, uppercase White, digits for empty runs. Require one king per color, w/b, rights made of KQkq or dash, target square or dash. Missing or unparsable counters default to 0 and 1. Emit six fields, canonical rights order. Parsing checks structure and kings, without proving reachability. Preserve a double push's midpoint in FEN even when uncapturable.

1. Generate sliding rays until blocked, knight jumps, adjacent king moves, single pawn advances into empties, two from home through empty squares, diagonal enemy captures, and en passant only immediately after the double push. Replace last-rank pawns with queen, rook, bishop or knight on pushes and captures. Reject friendly captures and moves exposing the moving king, including pinned en passant after removing the bypassed pawn. Use attacked squares including pawn diagonals and opposing king adjacency.
2. Castle with the right, matching home king and rook, empty intervening squares and safe start, transit and destination for the king. Move rook to f/d. Clear both rights on king move and the relevant right on home-rook move or capture. Reset halfmove on pawn moves or captures, increment otherwise. Increment fullmove after Black. Switch side. Make/unmake must restore all state including hashes and captures.
3. UCI moves concatenate source and target plus lowercase q/r/b/n for promotion, e.g. e1g1 or a7a8n. Generate SAN before mutation using legal alternatives for file, rank or both disambiguation, pawn capture file, x, destination, =Q etc., O-O/O-O-O and + or # after checking replies. Cache SAN and positions by ply with start at 0. Refuse illegal moves or play after a result without mutation.
4. Adjudication wins precedence. Else no legal moves gives `checkmate` for the opponent if checked or `stalemate` if safe. Then test halfmove ≥150 (`seventyFiveMoveRule`), `insufficientMaterial` (bare kings, one total minor, or only bishops all on one square color besides kings), then `fivefoldRepetition` including the initial position. Compare first four FEN fields, replacing en passant with dash unless a legal capture exists. Under [FIDE 9.2, 9.3 and 9.6](https://handbook.fide.com/chapter/E012023), the player to move may claim `threefoldRepetition` or `fiftyMoveRule` (≥100 halfmoves) now or by specifying a qualifying legal move before playing it. Store the claim as an adjudication without adding the intended move. On Mac, Game → Claim Draw and the toolbar offer these choices on local human turns only. Autoplay continues until a terminal result. Scan these keys newest first for the last known ECO and opening name.
5. On unfinished games allow `resignation`, `drawAgreed` and flag fall. Flagged player loses by `timeForfeit` unless the opponent has just king or king with one bishop or knight, giving `timeoutWithInsufficientMaterial`. This per-side approximation differs from the whole-board dead-material test. Undo clears an off-board adjudication first, otherwise pops one ply, key and position.

**Experimental Rust only** — [Bughouse](docs/BUGHOUSE.md) and engine/src/bughouse.rs define standard boards A/B with A-white plus B-black versus the reverse. Transfer captures to the partner, demoting promoted pieces to pawns. A drop such as N@f3 consumes one available piece onto an empty square and must leave the king safe. No pawn on ranks 1/8. A home-rank dropped pawn may double-step. Wait on stalemate or check blockable by a possible future drop even with an empty bank. Unblockable mate or trusted forfeit ends both boards. Omit standard material, repetition and fifty-move draws. A service still needs atomic event ordering, authorized seats, authoritative clocks, deduplication, versions, reconnect and policy at 20,000 actions. No playable app mode.

## Engine behavior and contracts

[Search](engine/src/search.rs) uses bitboards, attack tables, reversible moves and Zobrist keys. Build a tapered handcrafted [evaluation](engine/src/eval.rs) with material, piece-square terms, mobility, pawn structure, bishop pair, open files, seventh rank, king shelter and pressure, and drawish endgame scaling. Use iterative deepening alpha-beta principal variation search with aspiration windows, quiescence, transposition table, capture exchange estimates, killers, counter-moves and quiet/capture histories. Include null move, reverse futility, razoring, ProbCut, futility, late-move and exchange pruning, depth reductions, check and singular extensions, correction history and optional lazy SMP sharing the table. Preserve legal fallback on interrupted search. Pin one thread and fixed depth for comparisons. For exact evaluation numbers retain baseline weights, ordering, tie breaks and pruning constants from those files.

[Procedure](engine/src/procedure.rs) analyzes legal candidates for threats, forks, pins/line tactics, attacks, defense, least valuable unit and verification against replies. Rank candidates, keep the heuristic recommendation, prefer an enabled legal built-in book hit, otherwise try forced mate by checks then root search. Search can overrule the heuristic. Compare the original choice at matching depth when available and explain the actual decision, decisive step, expected SAN line and evaluation. No move on an empty legal set. Style codes 0 Balanced (also fallback), 1 Tactical, 2 Positional, 3 Beginner-friendly. Balanced uses one root line, others request four. Tactical favors checks and gains, positional favors quiet play, pins and fewer loose pieces, beginner uses skill 7 instead of 20. These are qualitative. Never manufacture analysis for book moves.

For closer engine parity use integer arithmetic and the following rules.

* [Built-in book](engine/src/book.rs) skips hash-prefixed lines. Tab-separated repetition key then space-separated uci:weight entries, or key, ECO, name for openings. Keep legal entries with weights floored at 1. Use weighted xorshift64* selection, wall-clock entropy when seed 0. The snapshot was pruned at Stockfish depth 12 within 30 cp. In UCI bypass book on searchmoves, infinite, ponder or mate requests.
* Procedure score is 1,000,000 for mate or draw value for stalemate. Otherwise use capture gain minus reply risk plus max(fork gain, pin + skewer + pile-on, threat gain / 4 + 10 if checking or threat gain / 4 otherwise), plus half quiet score, plus max(0,(1000 − exchange value)/50), minus 15 per loose piece. Keep first tied candidate. Evaluation text is signed pawns to one decimal or “mate in N” / “mated in N”.
* For Tactical add clamp(capture gain / 12 + fork gain / 12 + attack value / 2 + check bonus 12, 0, 30) to root score. For Positional add clamp(quiet / 8 + pin / 12 + skewer / 12 − 4 × loose pieces, −25, 25). Beginner uses a deterministic FEN seed. [Reduced skill](engine/src/strength.rs) caps depth at level + 1 and nodes at 400 × 2^(floor(min(level,14)/2)+3) below level 20.

### Local ABI

Keep the exact signatures in [epsilon_engine.h](engine/include/epsilon_engine.h), [module map](engine/include/module.modulemap), [serializer](engine/src/ffi.rs) and [Swift bridge](Sources/ChessCore/Engine.swift). C strings are NUL-terminated UTF-8. Caller frees each owned JSON string exactly once with ec_string_free, each opaque ECGame with ec_game_free. ec_version is borrowed static text. Serialize mutation per handle. Colors, limits and styles use uint32_t, flags use C bool.

* ec_game_new(fen) defaults null/empty to standard and returns null for invalid FEN. ec_game_play(handle,uci) returns success. ec_game_undo, ec_game_resign(color), ec_game_agree_draw and ec_game_flag(color) operate on the handle. ec_game_claim_draw(handle,uci) returns success for a valid intended move or a valid current claim with null UCI. Refresh ec_game_state after changes.
* State object contains fen, side ("white"/"black"), inCheck, fullmove, halfmove, board[64] (null or {color,kind} using lowercase names), legal[], drawClaims[] (nullable uci and reason text), history[], result (null or {kind,winner,text} with nullable winner), adjudicated boolean, position (UCI command body) and opening (null or {eco,name}). Return empty legal on a finished game. History rows use uci,san,from,to. Example legal row
  ```json
  {"uci":"e2e4","san":"e4","from":12,"to":28,"promotion":null,"castle":false,"enPassant":false}
  ```
* Command bodies use `startpos` or `fen <FEN>`, optionally ` moves <uci> ...`. Replay from the root to retain history. Omit the word position in ABI calls. ec_decide(body,max_depth,time_ms,mate_moves,use_book) or ec_decide_with_style with appended style returns null on parse failure/no move. Clamp depth to at least 1. Zero ms removes time limit. App defaults mate_moves to 3. Fixed-depth analysis disables the book and uses Balanced. JSON carries uci,san,from,to,source,label,nullable numeric step,summary,notes[{step,title,text,decisive}],line and nullable evaluation text. Sources are checkmate, fork, pin, skewer, attack, defense, quiet, damageControl, stalemate, combination or book.
* ec_accepts_draw(body,color,depth,time_ms) and ec_has_mating_material(fen,color) return bool. ec_move_quality(body,uci) returns {label,loss} with nullable integer loss or null if unavailable. epsilon-calibration [depth] reads one command body per line, flushes evaluation text or null per line, defaults depth 4, exits 2 on invalid depth.

### Standalone UCI and Mac client

[Console](engine/src/bin/uci.rs) reads newline commands, flushes reply lines and keeps input responsive during search. For `uci` send `id name Epsilon Chess 0.2.0`, `id author Epsilon Records`, options then `uciok`. Answer `isready` with `readyok`. Finish prior work before replacing position or search. `ucinewgame` restores start and clears hash. `position <body>` installs only on successful replay. Use `setoption name <name> [value <value>]`.

| Options | Type, initial value and limits |
|---|---|
| Threads, Hash, MultiPV | spins 1 (1–256), 16 MiB (1–65536), 1 (1–256) |
| Skill Level, UCI_Elo | spins 20 (0–20), 2400 (1000–2400). LimitStrength maps Elo linearly to rounded level 0–19 |
| Move Overhead, nodestime | spins 10 ms (0–5000), 0 (0–10000) |
| Ponder, UCI_LimitStrength, UCI_ShowWDL, OwnBook | checks false, false, false, true |
| Clear Hash, Debug Log File, NumaPolicy | button, string empty, string auto (no thread binding) |

Support go with wtime btime winc binc movestogo movetime (clock units ms), depth, nodes, mate, infinite, ponder and searchmoves UCI list. Handle stop, ponderhit and quit. Report info depth, seldepth, multipv (1-based), score cp or mate relative to side to move with optional bound and WDL, nodes, nps, hashfull, tbhits, time and pv coordinates. Allow currmove updates, direct book replies and `bestmove <uci> [ponder <uci>]`, 0000 when no legal move. UCI uses the search without the teaching trace. Preserve diagnostics perft N, go perft N, d, eval, flip, compiler, export_net, bench and speedtest. There is no trained network dependency.

[AppChessEngine](Sources/EpsilonChessApp/AppChessEngine.swift) starts a fresh trusted local executable per external request. Send uci, wait up to 8 s for uciok, set MultiPV if advertised and requested above 1 (clamp to engine max and 5), isready, wait up to 8 s for readyok, position with history then go movetime ≥1 ms or go depth ≥1. Search timeout is max(30 s, requested seconds + 15). Collect ranked PV and score, convert only legal prefixes to SAN and require a legal bestmove. Show engine attribution and lines without native notes. On cancellation terminate/reap child and discard reply. On launch, handshake, timeout or move failure disclose Epsilon fallback in ordinary play. Never silently substitute an engine in a match.

The separate [ChessCore consensus API](docs/engine-consensus.md) accepts unique trimmed IDs and resolved paths, runs 2 concurrent by default (1–4), one deadline per started process and 1 MiB output cap. Reject failed/illegal votes, no fallback. Require two surviving votes for agreement. Use exact matching principal scores, convert cp to White-relative pawns, preserve textual mates. Do not promise sandboxing or independence of wrappers. CoachEvidence, Counterfactual, OpeningCandidate, PlayerMoveModel and PlayerPerformance in Sources/ChessCore are reusable helpers. Require fully legal UCI replay of 1–256 moves for coach evidence (initial FEN, UCI, SAN, final FEN), 1–128 for opening candidates. Simulate counterfactuals on a fork with legal first alternative and 1–256 total simulated plies, stopping at result or missing/illegal reply. Normalize legal observed move counts by four-field FEN for player distributions. Report count, mean and median over finite nonnegative pawn losses only. Their presence does not imply a hosted coach, rating service or integrated consensus UI.

## Mac interaction and lifecycle

Launch the SwiftUI game window after acquiring the exclusive session lock.
Ignore obsolete interface preferences and keep the existing bundle identifier,
saved game, library, annotations and settings. Reject a second writer.

See [window](Sources/EpsilonChessApp/EpsilonChessApp.swift), [layout](Sources/EpsilonChessApp/ContentView.swift), [board](Sources/EpsilonChessApp/BoardView.swift), [commands](Sources/EpsilonChessApp/GameCommands.swift), [state transitions](Sources/EpsilonChessApp/GameModel.swift) and [visual reference](docs/screenshots/macos-main.png).

* Open a native resizable game window (1240×820 default) plus Settings. Place Move History on the left and Engine Reasoning on the right, flush against the largest square board that fits. Reserve 510 pt total for both panes at minimum. Use 36 pt bold for Your move. Show timeout in a prominent red banner. Keep the board square, with player/clock strips, controls, scrollable history and explanation panel usable at constrained sizes. Mirror game actions in focused-window menus. Support native fullscreen Ctrl-Cmd-F, Settings Cmd-comma, new White/Black game Cmd-N/Shift-Cmd-N under File, open/save PGN Cmd-O/S, copy PGN/FEN Option/Shift-Cmd-C, undo/redo Cmd-Z/Shift-Cmd-Z (text first, otherwise moves), board annotation undo U, flip/resign Option-Cmd-F/R, hint/analyze Shift-Cmd-H/A, history steps Cmd-arrow and ends Option-Cmd-arrow. Disable unavailable actions. Start White against Epsilon unless restoring. New Game offers White, Black, same-device two-player, Computer vs Computer, PGN, FEN, library, tournament and gallery. Reset transient state and history, load preferred clocks, orient human at bottom (White locally), launch reply immediately when playing Black. Flip reverses both axes independent of side.
* Classic 2D green by default. Display ranks/files, previous move, selection, legal dots, checked or mated king, hint, annotations and destination quality when applicable. 3D uses SceneKit, orbit drag, scroll/pinch zoom and consistent square picking. Keep keyboard focus distinct. Arrow keys move visually within bounds, Return/Space uses active tool. Escape first returns to move tool, otherwise clears premove, pending and promotion. Provide VoiceOver square buttons with square, piece, state, hint and activation. Play optional move, capture, castle, promotion, check, checkmate and timeout cues.
* On a live human turn tap own piece to select, retap to clear, another to switch. Tap legal target or drag/drop. Invalid drops never commit. Multiple promotions open a choice unless autoQueen. With confirmMove stage Play/Cancel before mutation. While the computer thinks allow a single cancellable coordinate premove via taps when enabled. After its reply consume once, verify owner, turn and legality on the new position, resolve special flags from legal moves, prefer queen on unspecified promotion, then apply normal confirmation. Discard invalid, stale or terminal queues. No premoves in local two-player, review or matches.
* Commit atomically after checking time and legality. Invalidate outdated analysis, update history, annotations, clock, sound, quality and save, then schedule the next actor. Run search off the UI thread. Accept only current game/request and unchanged position. Cancel or invalidate work on replacement, flag, resignation or stop. Surface status in order of match error, active match progress, review ply, timeout, result, considering draw, thinking, draw reply, turn with check. A terminal game stops clocks and play, keeps history, export and review.
* Resign after at least one move outside review/match, confirming by default. In casual play against Epsilon, allow one offer per human turn after play starts or from an eligible loaded ending. Use [exact tablebase draws](docs/draw-offers.md) for acceptance and at most one Epsilon offer per game after its move. Only the player can accept that offer. Ignore stale replies.
* Undo and redo are on by default in casual games, timed or untimed, and never offered in competitive play, review or engine matches. Undo cancels search and draw offers. Remove an adjudication alone, except a flag fall. Otherwise undo one local ply or return to the human turn against the computer. Restore both clocks to the start of that turn. Redo restores the moves, result and clocks until a new move or result. Drop discarded branch's feedback.
* [Clock](Sources/ChessCore/Clock.swift) presets in minutes+increment seconds are 1+0, 2+1, 3+0, 3+2, 5+0, 5+3, 10+0, 10+5, 15+10, 30+0, 30+20. Allow untimed or finite custom 0.1–180 minutes and 0–180 s. Classify base seconds + 40 increments below 180/600/1800 as Bullet/Blitz/Rapid, else Classical. Ordinary first two plies are free without increments. Start after Black's first move. Matches start immediately. Subtract elapsed at commit even between UI ticks. At ≤0 reject move and adjudicate, else add increment on charged turns. Timed search depth cap 64, seconds = half of max(0.05,min(remaining/30 + 0.75 × increment,remaining/6)), match minimum after halving 0.05. Untimed cap 8 below 3 s, otherwise 12.

### Review, study and coaching

Select history to display the position and last move at that ply without mutating live history. Block during thought, draw decision or match. Resume Live Game or select latest to return (allow final competitive review after result). Review is no clock pause guarantee. Hint requires noncompetitive human turn. Show suggestion, source, principal line, evaluation and expandable reasoning where present.

* **Live labels** follow [quality v1](docs/move-quality.md). When enabled permit local feedback or completed competitive review only. Use serial native analysis independent of playing engine. Validate move, exact book hit yields Book. Else require ≥2 legal moves and complete equal-depth 3 root scores. Best includes raw ties. Clamp cp to ±1000 and map mates to signed 1300 before subtracting played from best. Remaining adjusted losses 0–10 Excellent, 11–30 Good, 31–79 Inaccuracy, 80–199 Mistake, ≥200 Blunder. Great requires a nonnegative best with all alternatives losing to forced mate. Brilliant requires a best quiet queen offer forcing its capture and mate next move against every reply. Suppress inconsistent/missing data. Key results by game, ply and task ticket. Late completion may update only its unchanged row. Hide/cancel on disable.
* **Analyze Game** requires moves, no match, thought or draw decision, competitive game finished if applicable. Snapshot all N+1 positions, evaluate sequentially at fixed depth (default 4) using selected engine, show progress and Stop, reject stale run ID or changed moves. Graph White perspective (baseline alternates sign by ply), show SAN, best alternative and decisive lesson. For numeric side-to-move pawn scores use max(0,before + after). Classify Best below first cutoff, then Inaccuracy/Mistake/Blunder beginning at 0.25/0.60/1.50 standard, 0.40/0.80/2 lenient or 0.15/0.40/1 strict. Missing pair gives Unrated.
* **Estimated accuracy** requires native depth 4 and compatible empirical model. [Calibration](docs/accuracy-calibration.md) is revision-specific. The checked-in [JSON](Sources/ChessCore/Resources/accuracy-calibration.json) matches the 0.2.5 engine tree `a8c3aba0de8b2ab1a2dc513aa850eebac7af235a`. Packaging a different tree replaces the bundled model with a pending resource and suppresses accuracy. Never relabel coefficients. For a valid matching calibrated schema 1 model use E(cp) = 1/(1+exp(−slope × clamped cp)), positive finite slope and positive symmetric clamp. Take the rounded harmonic mean of positive numeric move retentions 100 × min(1,E(−after)/E(before)), omitting missing and mate values. No usable pairs gives no score. Recalibration needs a licensed reference dataset and validation.
* Square and arrow tools toggle highlights or connect source and destination. Reject self-arrows. Repeat an arrow to remove it or erase all from a source. Support note, removal and clear at each history prefix. Opening Explorer forks the displayed ply, plays legal continuations with opening name, Back bounded by root and Reset. Save named lines including child branches. Reconstruct by replaying prefix then continuation. Reject illegal branches. Only explicit promotion replaces the main record, resets clocks and restarts applicable play. Repertoire saves named current positions with ECO/name, replaces identical FEN, supports copy, load and deletion.

## Interchange and persistence

[PGN writer](Sources/ChessCore/PGN.swift) and [reader](Sources/ChessCore/PGNImport.swift) operate on a single UTF-8 game. Export full record as epsilon-chess-game.pgn, displayed position as epsilon-chess-position.fen. Support clipboard and file destinations. Surface read, parse, write or link errors without partially replacing the game. Load FEN validates before stopping current work, sets human to move, clears flip and history and uses preferred time control. PGN opens untimed against computer with human to move.

* Sort tag names alphabetically. Defaults Event "Epsilon Chess game", Site "Epsilon Chess", Date UTC yyyy.MM.dd, Round "-", White "White", Black "Black". Set Result and final token from game (* ongoing, 1-0, 0-1 or 1/2-1/2). Add SetUp "1" and FEN for nonstandard start. App adds Annotator "Epsilon Chess", TimeControl "-" or base seconds+increment seconds. Match headers override names, event and control where present. Escape quotes and backslashes, flatten newlines. Blank line then SAN tokens, wrap between tokens at 80 characters and end with newline. Mainline numbering always starts at 1 on even zero-based ply indices, even for custom starts. Preserve this limitation.
* Append brace comments by ply (0 before first), replace braces in text with parentheses. Trim note and append sorted green square tags and ordered green arrow tags, e.g. `1. e4 {Center [%csl Ge4] [%cal Ge2e4]} e5 *`. For analysis export replay nested UCI alternatives at their branch ply, emit parenthesized SAN and omit empty/invalid branches.
* Read quoted headers, FEN if supplied, remove brace and semicolon comments, nested parentheses, separate $ NAGs, move numbers and ep/e.p. markers. Normalize zero castling to O and strip trailing +#!? for matching generated legal SAN. Stop at first result token overriding header. Reject unplayable SAN or bad FEN. Imported metadata retains result token but ordinary replay derives board result from moves. The optional `EpsilonDrawClaim` tag carries `current` or an intended UCI move. Validate the claim and drawn result against the complete main line before restoring it. Older local archives with a matching repetition or fifty-move result restore that claim before timeout detection. Comments, branches and other off-board adjudications do not round-trip into ordinary live state. Reopening match archives preserves Event/White/Black/TimeControl and interprets a finished token on a nonterminal board as flag fall by side to move.
* Share builds `https://play.epsilonchess.org/share#pgn=1.%20e4%20*` or same with `fen=` and displayed FEN. Use URLComponents percentEncodedQuery for one fragment item, including full annotated PGN in actual replay links. Copy only. The fragment exposes contents to recipients and reader code. No server upload, shortener or guaranteed browser support here.

### Storage contract

Preserve UserDefaults domain `com.epsilonrecords.chess` for the packaged app. [Settings](Sources/EpsilonChessApp/AppSettings.swift) persist immediately. Defaults and raw alternatives follow. Reset settings independently of library and learned data.

* Strings pieceStyle classic/diagram/epsilon/letters/tokens, boardTheme green/wood/blue/slate/epsilon, boardPerspective flat/cinematic (3D, migrate legacy isometric to cinematic), appearanceMode system/light/dark, analysisSensitivity standard/lenient/strict, engineChoice epsilon/external (first is default). Empty externalEnginePath and timeControl (otherwise e.g. "3.0+2.0" minutes+seconds). Numeric thinkingTime 1.5 seconds (choices 0.5, 1.5, 3, 5, 10), playingStyle 0, multiPVLines 3 clamped 1–5.
* True showCoordinates, showLegalMoves, highlightLastMove, liveQuality, confirmResign, enablePremoves, showExplanations, useOpeningBook, soundsEnabled, allowTakebacks. False autoQueen, confirmMove, learnOpeningMoves.

Unless specified, structured values are JSONEncoder Data with exact camelCase keys, optional nil omitted, Date numeric seconds since 2001-01-01 UTC, UUID strings. Arrays preserve order except sets. Example **savedCurrentGame** v2

```json
{"version":2,"humanColor":0,"moves":["e2e4","e7e5"],"timeControlMinutes":3,"timeControlIncrement":2,"whiteSeconds":180,"blackSeconds":180,"startFEN":"rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1","isLocalTwoPlayer":true}
```

Read v1 or v2. Example v1 `{"version":1,"humanColor":0,"moves":[]}` defaults to standard, human White vs computer, untimed. Require version, humanColor and UCI string array. Unknown color falls back White. Validate entire replay before assignment. Unknown version, corrupt data, invalid start or illegal sequence leaves initial model. Missing color time defaults to base if minutes and increment exist. Charge elapsed up to snapshot only. Restart unfinished clock at restoration if ≥2 plies and resume computer turn if due. Never restore staged UI or pending analysis.

Prefer savedCurrentGame bytes over interruptedMatch.v1 even if decode fails. An active match leaves any ordinary save intact, otherwise writes the interrupted key in local two-player mode. Do not autostart match executables on relaunch. Ordinary persistence clears interrupted state. Archive a finished game before clearing its save. Report encoding failures, retaining recoverable state. For replacement migration, copy existing defaults before conversion, decode stores independently, validate replay and read back new data before retiring old values. Leave unknown or corrupt originals recoverable. This backup policy is a migration safeguard, beyond the baseline's silent decode fallbacks.

| Key | Shape and behavior |
|---|---|
| archivedGames.v1 | Newest first array of {id,playedAt,result,timeControl?,pgn,engineMatch?}. Result is description, control is display label. Ordinary ID = start FEN + pipe + space-joined UCI + pipe + result kind. Deduplicate IDs. Match IDs use UUID, also fallback detector if flag absent. Left untouched after migration to v2, for older builds. |
| archivedGames.v2 | {version:2,legacy,games}. `legacy` holds the exact v1 bytes. No retention cap. On Mac each write first replaces and verifies `library-recovery.json`. See [library storage](docs/game-library.md). Review via PGN or delete by ID. |
| boardAnnotations.v1 | Dictionary keyed by start FEN + pipe + space-joined UCI prefix, including trailing pipe at root. Values e.g. {"squares":[28],"arrows":[{"from":12,"to":28}],"note":"Center"}. |
| analysisVariations.v1 | JSON **string** array of {id,name,parentID?,gameStartFEN,prefixMoves,continuationMoves,savedAt}. UUID links, UCI arrays. |
| openingRepertoire.v1 | JSON **string** array of {id,name,fen,opening?,eco?,savedAt}. |
| learnedOpeningBook.v1 | {moveCounts:{first four literal FEN fields:{uci:count}}}. When enabled record legal ordinary play through fullmove 20. Before ordinary engine dispatch prefer highest count legal move, ascending UCI tie break. Do not reinforce a learned reply itself. Reset separately. |
| engineMatchSettings.v1 | {firstEngine,secondEngine,games,firstEngineStartsWhite,minutes,increment,useOpeningBook}. Each side {choice,executablePath}. |
| engineMatchReports.v1 | Latest 50 complete series, each {id,startedAt,completedAt,settings,games}. Game array entries {id,gameNumber,firstEngine,secondEngine,firstEngineColor,resultCode,playedAt,pgn} with display names and White/Black color. |
| engineMatchLessons.v1 | {enabled,games} with up to 200 newest unique {id,white,black,winner?} first two UCI moves and optional White/Black winner. |

## Engine events and optional components

[Computer vs Computer](docs/engine-matches.md) starts with two Epsilons, 2 games, first White, 3+2, book on. Validate each external executable before changing state. Allow even 2–20 games, finite 1–60 minutes, 0–60 s increment. Each game starts fresh, swaps colors by index, uses a new UUID, independent clocks and one search at a time (MultiPV 1 for external). Show game number, actor, standings and stop. No manual moves or review during match. Archive completed games with Event "Epsilon Chess Engine Match". Score from first engine's assigned color (1/½/0), save final report only after series completion. Stop converts current board to timed local game. Engine failure or invalid result stops with message, restoring prior ordinary save if available, else keeping local board.

[Self-play lessons](Sources/EpsilonChessApp/SelfPlayLessons.swift) default enabled only for eligible local native self-play. Record standard starts with ≥2 plies ending on board, excluding clock and stopped games. Count draws + losses − wins per legal move for White's first move and Black's reply conditioned on White's move. Flag only greatest positive total, tie ascending UCI. If the book selects that move, search again without book under same limits and disclose recheck. Same move may win. Collect even with book off. Disable suspends collection/use. Reset leaves human learning, archives and standings untouched.

* [Gallery](Sources/EpsilonChessApp/EngineGalleryView.swift) lists Stockfish, Leela Chess Zero and Fairy-Stockfish. User-requested latest GitHub release lookup chooses first compatible macOS architecture or universal zip/tar.gz, downloads to Downloads without overwrite, reports failures and offers official release page. Never auto-extract or run. Register regular executable paths as engineGallery.stockfish/lc0/fairy, unregister without file deletion. User must trust binaries and supply any required weights.
* [Tournament](Sources/EpsilonChessApp/EngineTournamentView.swift) separately runs user-provided cutechess-cli with two UCI executables, games 2 per round, repeat, concurrency 1, recover, rating interval 1, combined log, stop and match-UUID.pgn in chosen directory. Persist match. prefixed epsilonPath, opponentPath, cuteChessPath, pairs, secondsPerGame, incrementSeconds, outputDirectory. Default 10 pairs at 60+1. Keep distinct from CI fastchess.
* [Mistake Replay](training/README.md) is a separate Python 3.10+ SQLite trainer using chess==1.11.2. Add pre-move FEN, played UCI and corrected UCI. Practice oldest due, Return exits. Exact recall advances 1/3/7/14/30 days then 30 repeatedly. Other legal move resets streak and retries after 10 minutes. Illegal input leaves schedule. Default ~/.epsilon-replay.sqlite3, override --db. No engine verification of correction.
* [Static website](docs/WEBSITE.md) serves public/ directly on Netlify with [headers and redirects](netlify.toml), apex epsilonchess.org, privacy and 404 pages, local theme/navigation scripts, [font license](public/fonts/LICENSE.txt), screenshot, GitHub release and browser play links. Preserve no third-party tracking. No server build step.

## Reproducible build and verification

Use a clean checkout at the reference SHA, default Cargo target directory, Git metadata intact, Rust stable with rustup and checked-in Cargo.lock. Record tool versions, host, commit and engine tree. Run one heavy job at a time on small hosts. Use hosted CI for macOS and benchmarks. These commands reproduce the build procedure without promising byte-identical signatures or unpinned toolchains.

```sh
git rev-parse HEAD HEAD:engine
rustc -Vv
cargo -V
cargo test --locked --release --manifest-path engine/Cargo.toml -j 1
cargo build --locked --release --manifest-path engine/Cargo.toml --bin epsilon-engine
# On x86-64 Linux, as in Ubuntu 24.04 CI
scripts/build-uci-release.sh linux
# Offline policy checks with Python 3.11+, PyYAML and Node
python3 -B scripts/test_release.py
node scripts/check-site.mjs
```

On macOS use Xcode 16 with Swift 6, command line tools, Python 3 and Rust stable. Allow initial target downloads. Run from repository root with disposable generated build directories. The scripts replace build outputs.

```sh
xcodebuild -version
swift --version
scripts/build-engine.sh
swift build -c debug
swift test -c debug
swift test -c release -Xswiftc -enable-testing
scripts/bundle-app.sh
scripts/build-uci-release.sh macos
codesign --verify --deep --strict "build/Epsilon Chess.app"
swift run EpsilonChess
```

[Framework script](scripts/build-engine.sh) builds aarch64-apple-darwin and x86_64-apple-darwin release static libraries targeting 14.0, combines with lipo and packages headers as Frameworks/EpsilonEngine.xcframework. Rebuild after engine edits before Swift. [Bundler](scripts/bundle-app.sh) builds the Swift executable for the build host, embeds the universal UCI helper, copies EpsilonChess_ChessCore.bundle, checks calibration schema/revision, creates ICNS via sips/iconutil, writes Info.plist with version, build and engine tree, ad-hoc signs and zips build/EpsilonChess.zip. Do not assume a universal GUI. First launch may need Finder Open because it is unnotarized. [UCI packaging](scripts/build-uci-release.sh) smoke tests handshake and move, emits dist/epsilon-engine-macos-universal or dist/epsilon-engine-linux-x86_64 plus SHA-256 sidecar.

[Release policy](.github/workflows/release.yml) and [publisher](scripts/release.py) require explicit authorized first-attempt manual dispatch on main with reviewed Cargo/lock stable X.Y.Z and exact main SHA after checks. Only the successful first-attempt [main push](.github/workflows/build.yml) supplies [verified release artifacts](docs/ci-release.md) for its exact commit. No automatic publication on push. Reserve fresh vX.Y.Z, respecting historical 1.x and legacy build tags, prepare new draft with EpsilonChess-vX.Y.Z-macOS.zip, both engines, SHA256SUMS.txt and release notes, verify digests and main/tag again before promoting latest. On ambiguity inspect tags, drafts and releases. A reservation or ambiguous write consumes the version. Never overwrite, delete or rerun a publisher. A clean unreserved state permits fresh authorized dispatch.

For strength evidence follow [benchmark policy](docs/BENCHMARKING.md) and [paired protocol](docs/elo.md). Use CI fastchess, fixed opening suite scripts/openings.epd, paired swapped colors, fixed controls, recorded binaries/options/hardware, PGNs, W/D/L, uncertainty and regression versus baseline. Nightly and relevant main pushes use the full [configured gauntlet](.github/workflows/elo.yml). Distinguish nominal anchor settings, fit diagnostics and measured strength. No absolute rating follows from this spec.

## Deterministic acceptance suite

Compare semantic objects and legal sets, ignore elapsed times, generated IDs and current dates. Run each independent case from a fresh start unless given a FEN. Use a controllable clock and stubbed replies for UI tests. Baseline oracles include [perft](engine/tests/perft.rs), [procedure](engine/tests/procedure.rs), [bridge](Tests/ChessCoreTests/EngineBridgeTests.swift), [premoves](Tests/EpsilonChessAppTests/PremoveTests.swift), [matches](Tests/EpsilonChessAppTests/EngineMatchTests.swift) and [quality UI](Tests/EpsilonChessAppTests/QualityBoardTests.swift).

| Input | Required outcome |
|---|---|
| Start perft depths 1, 3, 5 | 20, 8902, 4865609. Restore FEN and hash after each traversal. |
| r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1 at depths 1, 3, 4 | 48, 97862, 4085603 |
| e2e5 then e2e4 | First rejected with no change. Second SAN e4, FEN rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq e3 0 1. Repetition key ends in dash. |
| f2f3 e7e5 g2g4 d8h4 | 1. f3 e5 2. g4 Qh4# 0-1. Checkmate, Black winner, legal array empty. Undo reopens Black turn. |
| g1f3 g8f6 f3g1 f6g8 twice | Intended claim at ply 7, current claim at ply 8. Repeat twice more for automatic fivefold at ply 16. |
| 7k/5Q2/6K1/8/8/8/8/8 b - - 100 1 | Stalemate ends play before a claim. |
| 7k/8/8/8/8/8/R7/K7 w - - 99 1 then a2a3 | Claim available before a2a3 or at 100. Automatic at 150 unless mated. From original position flag White instead and draw by timeout with insufficient material. Flag Black instead and White wins. |
| 4r1k1/8/8/3pP3/8/8/8/4K3 w - d6 0 1 | e5d6 illegal because it exposes e1. Repetition target omitted. |
| 7k/P7/8/8/8/8/8/7K w - - 0 1 | Four promotions on a8. a7a8n gives a8=N and insufficient material. |
| PGN `1.e4! {x} (1.d4 d5) e5 $1 2.Nf3 *` | UCI e2e4 e7e5 g1f3. Plain re-export movetext `1. e4 e5 2. Nf3 *`. Import `1. e5 *` fails without changing record. |
| Restore v2 sample above, wait 5 s then g1f3 | White 177, Black 180, Black running. At 180 s elapsed instead reject move and flag White. Replace saved e7e5 by e7e4 and reject whole snapshot. |
| After e4, queue g1f3 while waiting for e7e5 with confirmation enabled | Show pending Nf3 after reply. Cancel leaves two plies. Play instead commits third exactly once. Queued e4e5 must disappear after e7e5. |
| 5r1k/6pp/7N/3Q4/8/8/8/K7 w - - 0 1 and d5g8 | Native quality Brilliant. For ordinary complete root scores best 0 and played −79/−80/−200, expect Inaccuracy/Mistake/Blunder respectively. |
| Bughouse A e2e4 d7d5 e4d5, then B e2e4 | B Black has one pawn. P@e4 fails without spending it. P@e5 succeeds and empties that pocket. |
| Two-game series first engine starts White, results 1-0 then 1/2-1/2 | First engine 1.5 points, second 0.5. Interrupted third-party process returning illegal e2e5 from start must produce no substitute scored game. |

Interactive UCI transcript, send the next search only after receiving the preceding answer. Lines beginning > are input with marker removed. Ignore intervening option, divide and info lines.

```text
> uci
id name Epsilon Chess 0.2.0
id author Epsilon Records
uciok
> isready
readyok
> setoption name OwnBook value false
> position startpos
> go perft 3
perft 3: 8902 nodes in <elapsed> ms
> position fen 6k1/5ppp/8/8/8/8/5PPP/R5K1 w - - 0 1
> go depth 3
bestmove a1a8
> position startpos moves f2f3 e7e5 g2g4 d8h4
> go depth 1
bestmove 0000
> quit
```

## Parity sign-off

- [ ] Clean Linux build passes Rust tests, UCI transcript, stop/ponder and malformed position checks. Verify ABI ownership and JSON against Swift fixtures.
- [ ] Clean Mac debug and release tests pass. Inspect packaged app on supported architectures, resource availability and signature. Compare layout to screenshot at default and minimum widths, both orientations, keyboard, VoiceOver, 2D and 3D.
- [ ] Exercise both colors, local play, all special moves, flags, review, undo, draw, resignation, cancelled searches and stale replies offline. Verify competitive feedback gates independently.
- [ ] Import legacy defaults into an isolated domain, compare replay and clocks, exercise invalid records, annotations, archive separation, variation trees, library deletion, PGN/FEN and fragment decoding. Confirm settings reset preserves user data.
- [ ] Test self-play learning and opt-out, external failure and cancellation using trusted fixtures, stopped and completed series, no match auto-launch. Check site assets, trainer and optional integrations independently.
- [ ] Audit licenses and provenance, record SHA, toolchains, artifacts, checksums and test exceptions. Require separate authorization and evidence for benchmarks, calibration, sibling deployments or publication.
