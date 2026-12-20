# Engine-versus-engine match harness

## Native matches

1. On the macOS board, click **COMPUTER VS COMPUTER** or **NEW GAME → Computer vs Computer…**.
2. Select **White** and **Black** separately for game one. Leave both on **Epsilon Engine** for self-play. For an external side choose **External UCI engine** and enter the absolute executable path. Both paths can point to the same executable. You can also use two different paths or mix Epsilon with UCI.
3. Choose an even game count, base time, increment and opening book preference. Select **Pause after each game** to wait between games, then choose **Start Match**. Colors swap after every game. Each turn uses a fresh native search or UCI process. Each game resets both clocks.
4. During a pause, step through Move History or choose **Final Position** to see how the game ended. Both clocks stay stopped until you choose **Next Game**. The final game ends the match automatically.
5. Watch the board or click **Stop Match**. Open **NEW GAME → Game Library…** for individual completed games. Reopen **Computer vs Computer** for series standings and the latest lesson.

If an unfinished game is saved, **Stop Match** asks before discarding the current match position and resuming that game. Without an earlier game, the stopped position becomes a local two-player game. After a match finishes, **New Game** asks before replacing an earlier save. Cancel and reopen the app to resume it.

After relaunch, an interrupted match resumes as local play. Starting another match first saves that position as the active game. If the save or cleanup fails, the new match does not start.

Autoplay makes no optional draw claims. A match can continue past a third occurrence or 100 halfmoves without a capture or pawn move. Five occurrences or 150 such halfmoves end the game automatically, with checkmate taking priority. Earlier archived repetition and fifty-move draws retain their result when reopened.

### Local Epsilon self-play

**Learn from completed games** starts enabled. Switch it off between matches to suspend both collection and use. **Reset self-play lessons** clears only this evidence, preserving match reports, archives and the human opening book.

Each Epsilon self-play game that ends on the board contributes one record with its game ID, White’s first move, Black’s reply and the result. The app keeps the latest 200 on this Mac. Stopped, failed and clock-adjudicated games contribute nothing. A completed game still counts if you stop a later one. Only local built-in Epsilon vs Epsilon consults the records. Human games, competitive sessions, external engines, analysis and command-line benchmarks stay independent.

For White at the start and Black after the same first move, count draws plus losses minus wins per legal move. Recheck only the largest positive total (ties use ascending UCI spelling). For example, after a draw with 1.e4 e5 and no other evidence, White rechecks e2e4 and Black rechecks e7e5 after e2e4. The panel previews White and the reply to the latest first move. If the built-in book actually picks a flagged move, Epsilon runs its normal tactical search without the book under the same search limits. The decision summary explains the recheck. Search can keep the move. With the book off, evidence still accumulates but play stays unchanged.

This is a reason to spend search time, not proof that the opening caused the result. Draws encourage exploration. No neural training, forced moves, evaluation bonuses or measured strength gain are implied.

Automated macOS XCTest coverage drives unscripted native Epsilon vs Epsilon matches (using the bounded beginner-friendly profile), verifying move legality, on-board completion, archive/report/lesson persistence across relaunch, and native search rechecks when the results flag an opening. Split wins can leave no warning. A separate test uses two scripted repetition draws and supplies a matching book suggestion to a new match. It checks that the match commits the native search decision after reloading the lessons. A fixed-depth comparison verifies a different move for that example. Interactive macOS SwiftUI controls (**Computer vs Computer** selectors, **Learn from completed games**, lesson preview/reset, live board updates, **Stop Match**, and **Game Library** browsing) and live external UCI binaries in the desktop sheet remain manual checks.

On relaunch or engine failure the app prefers the game saved before autoplay. If there was none, it restores the interrupted board as a local game. Explicitly stopping replaces the saved game with the match position. Resuming the schedule and partial standings is deferred. Recovery does not automatically restart the match.

On macOS, cancellation wakes a waiting UCI reader. The app allows the direct engine process 250 ms to terminate before sending SIGKILL and waits up to one more second for exit notification. Wrappers that launch independent descendants must manage their own children.

## Command-line match runner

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
