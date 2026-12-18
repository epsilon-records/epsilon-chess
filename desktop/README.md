# Epsilon Chess for macOS with Rune

This opt-in client uses anomalyco/rune at `92819f25cdc4095386f09e4dc01f67701f904b90`.
The regular SwiftUI app remains the release and rollback path until parity and
save restoration have been verified on Mac. No service or second engine is needed.

## Build and run

On macOS 14+ with Xcode and stable Rust, run from the repository root in a
clean checkout. The existing bundle script refreshes the build directory.

```sh
scripts/build-engine.sh
swift test
cargo test --locked --manifest-path desktop/Cargo.toml --lib
scripts/bundle-app.sh
scripts/bundle-rune.sh
"build/Epsilon Chess Rune.app/Contents/MacOS/EpsilonChess"
```

The script creates a host-architecture, ad hoc signed app and ZIP alongside
the ordinary bundle. It copies resources and bundled tools from the baseline
bundle so the engine packaging work in PR #186 can flow through unchanged.
The Swift compiler flag RUNE_DESKTOP selects the new entry point only in a
separate scratch build. Rune runs in-process, calls the main-actor session
synchronously and reads owned JSON snapshots. GameModel, ChessCore and the
native Epsilon engine still validate moves, search, charge clocks, handle
cancellation and serialize games.

**Quit one client before opening the other.** The preview uses
`com.epsilonrecords.chess.rune-preview` and keeps UI preferences separate.
Games, archives, match settings and reports, lessons, learned openings,
annotations and repertoire stay in the shipping `com.epsilonrecords.chess`
store. Neither client copies or replaces the entire preferences domain.
For rollback quit Rune and launch
`"build/Epsilon Chess.app/Contents/MacOS/EpsilonChess"`.
Both builds acquire a per-user exclusive file lock before UI startup.
A competing launch activates the owner and exits with status 75. A crash
releases the lock automatically. Keep the lock file in place.
Older releases do not participate in this lock. No schema migration or
downgrade step is required.

## Workflow inventory

Rune owns the primary window. Tools opens the second page of actions.
The Mac host presents AppKit file dialogs and reuses SwiftUI/SceneKit
accessory panels with the same GameModel. Close Board to return to Rune.

| Area | Rune controls | Native accessory |
| --- | --- | --- |
| Play | White or Black vs configured engine, Local, flip, undo, draw, resign, promotion, move confirmation | Settings for engine, themes and sound |
| Board | Right-click to mark a square. Click or drag, arrows and Enter, Tab for actions, Escape to cancel. Green marks legal targets. Queue during search. | Board for 3D perspectives, notes, squares, arrows and accessible square navigation |
| Time | Clock cycles presets for the next game. Both clocks display remaining time. | Settings for custom controls |
| Matches | Match starts the saved configuration, initially two Epsilon games. Stop preserves the current position. | Setup for engine choices, clocks and reports, Event for tournaments, Gallery for engine details |
| Records | Copy and paste PGN or FEN, copy share links, First, Back, Next and Live | Open and Save dialogs, searchable Library |
| Coaching | Hint, Analyze, Halt, destination badge, evaluation, engine line and summary, Tools → Captions for untimed solo practice | Coach for graphs and move analysis, Board for reasoning and optional voice setup, Explorer and Repertoire for openings |

Remaining gaps include in-board drag preview, drawing arrows
on the Rune board itself, native menu shortcut parity, and VoiceOver validation.
The accessory panels still use SwiftUI. The preview build enables the optional
audio lifecycle only when GameAudio.swift is present. The music and reaction
controls and move legend depend on #191. The bundle verifier compares every
copied MacOS helper with the original, verifies nested signatures and checks
the extracted resources. A bundled UCI executable depends on #186.

## Cutover checks

In a disposable Mac account play a timed local game through both first moves,
quit, resume in Rune and compare FEN, clocks and PGN. Continue through a
promotion and replay, then quit and resume in the ordinary client. Compare
the archive and settings. Check the reverse direction, invalid PGN, flag fall,
keyboard and VoiceOver, queuing during search and stopping a match.
CI enables Rune's release tooling only for the disposable test build.
It plays a local opening, sets known clock values on the resulting save,
checks that both clients resume the clock, tests contention in both directions
and forcibly terminates each owner before verifying restoration in Rune.
The workflow captures both renders. These checks do not establish interactive
parity, audio quality, VoiceOver behavior or appearance on physical displays.
