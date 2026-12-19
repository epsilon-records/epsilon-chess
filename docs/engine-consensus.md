# Multi-engine consensus on macOS

Call `await EngineConsensus.analyze(position:engines:limits:parallelism:)` from ChessCore with
one `UCIConsensusEngine(id:executable:timeout:)` per trusted local UCI executable.
The runner uses the position's UCI history and requests positive movetime in seconds
(converted to milliseconds) or depth. Other SearchLimits settings are native-only.

* Each call runs two engines by default, clamped to 1–4 concurrent processes.
  Queue time does not consume an engine's timeout in seconds. One budget covers
  launch, handshake, readiness and search. OS launch and reaping can add latency.
  Cancellation stops refilling slots. Active searches retain their deadlines.
* Use stable, distinct IDs. Empty IDs, repeated trimmed IDs and repeated paths
  after symlink resolution are excluded before launch. Copies, hard links and
  wrappers can still represent the same engine. Callers must ensure independence.
* Each search owns a disposable direct child, forcibly stopped if still running
  at cleanup. Process descendants and engine-internal thread counts are unmanaged.
  Use standalone engines. Output is capped at 1 MiB per engine and commands must
  fit a nonblocking pipe write. No sandbox or global resource limit is provided.
* Missing, failed, timed-out and illegal responses supply no vote. Compare returned
  opinion IDs with the request to identify omissions. Agreement uses surviving
  votes only and is undefined below two. There is no native fallback.
* A legal bestmove can vote without a score. Only exact primary PV scores with a
  matching root are used. Centipawns become side-to-move pawns before the existing
  aggregator converts to White. Mate stays textual. Spread measures disagreement
  in reported scores, with no calibration across engines.

Open **Game → Compare Engines…** while idle outside a competitive game or live
timed game. The bundled Epsilon helper is offered when available. Choose two
distinct trusted local executables and click **Compare**. Each gets the displayed
position with its history, two fresh one-second searches and a five-second
deadline per round. Closing the sheet cancels further rounds. Results are
temporary and do not enter the game or influence move selection.

The view shows agreement per round and the absolute pawn score spread when
both scores are numeric. Stability counts engines repeating the same legal
best move in both rounds, excluding engines missing either vote. This small
sample is descriptive and does not measure playing strength.

Engines advertising the UCI_ShowWDL check option receive a request to enable it.
Only a matching primary line with an exact score and three nonnegative values
summing to 1,000 supplies W/D/L. White wins appear first even when Black moves.
No estimate is synthesized for missing values. Epsilon’s WDL is heuristic.
Different engines can use different models and calibration.
Run `swift test --filter UCIConsensusTests` on macOS with the engine framework built.
The tests use temporary shell executables and require no installed chess engine.
