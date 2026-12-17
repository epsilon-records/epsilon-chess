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

EPSILON-313 remains open for WDL, stability across searches and product integration.
Run `swift test --filter UCIConsensusTests` on macOS with the engine framework built.
The tests use temporary shell executables and require no installed chess engine.
