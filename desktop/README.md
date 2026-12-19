# Epsilon Chess for macOS with Rune

The Mac app launches SwiftUI by default. Choose Rune in Settings → Appearance → Interface on next launch and reopen the app. Rune uses anomalyco/rune at
`92819f25cdc4095386f09e4dc01f67701f904b90`. Both interfaces ship in
the same executable. Both interfaces use the same GameModel, ChessCore and
native Epsilon engine.

## Build and run

On macOS 14+ with Xcode and stable Rust, run from a clean checkout.
The bundler refreshes the build directory.

```sh
scripts/build-engine.sh
swift test
cargo test --locked --manifest-path desktop/Cargo.toml --lib
scripts/bundle-app.sh
open "build/Epsilon Chess.app"
```

For SwiftPM development, run `scripts/build-engine.sh` and
`scripts/build-rune.sh` first, then `swift run EpsilonChess`. Rebuild the
corresponding native library when changing the engine or desktop crate.
The development executable finds Rune under the source checkout. The
packaged app only loads its signed copy under Contents/Frameworks.

## Rollback and recovery

Quit Epsilon Chess, then launch the same executable with the fallback flag.

```sh
"build/Epsilon Chess.app/Contents/MacOS/EpsilonChess" --swiftui
# For an installed copy
open -na "/Applications/Epsilon Chess.app" --args --swiftui
```

The flag applies to one launch. For SwiftPM use `swift run EpsilonChess --swiftui`.
The override skips the Rune library. The next normal launch uses the saved choice. Both modes keep the original bundle identifier and defaults
domain `com.epsilonrecords.chess`, including active games, archives, preferences,
lessons and annotations. No conversion or copy is needed.

Both modes acquire the same exclusive session lock before UI startup.
A competing launch activates the owner and exits with status 75. A crash
releases the lock automatically. Keep the lock file in place. Quit any older
build that predates locking before opening the current app.

## Workflow inventory

When selected, Rune owns the primary window. Tools opens the second page of actions.
The Mac host presents AppKit file dialogs and reuses SwiftUI/SceneKit
accessory panels with the same GameModel. Close Board to return to Rune.

| Area | Rune controls | Native accessory |
| --- | --- | --- |
| Play | White or Black vs configured engine, Local, flip, undo, draw, resign, promotion, move confirmation | Settings for engine, themes and sound |
| Board | Right-click to mark a square. Right-drag to draw an arrow or repeat to erase it. Click or drag a piece, or use arrows and Enter or Space. Tab reaches actions and Escape cancels. Green marks legal targets. Queue during search. | Board for 3D perspectives, notes, squares, arrows and accessible square navigation |
| Time | Clock cycles presets for the next game. Both clocks display remaining time. | Settings for custom controls |
| Matches | Match starts the saved configuration, initially two Epsilon games. Stop preserves the current position. | Setup for engine choices, clocks and reports, Event for tournaments, Gallery for engine details |
| Records | Copy and paste PGN or FEN, copy share links, First, Back, Next and Live | Open and Save dialogs, searchable Library |
| Coaching | Hint, Analyze, Halt, destination badge, evaluation, engine line and summary, automatic offline voice in untimed solo practice, Silence or Speak above the board, Tools → Captions for text only | Coach for graphs and move analysis, Board for reasoning and optional voice setup, Explorer and Repertoire for openings |

Use File, Game and Analysis for native shortcuts. Command-N starts a new
game as White and Shift-Command-N selects Black. Command-O opens a PGN.
Option-Command-Z, F and R take back, flip and resign. Shift-Command-H
and A request a hint and open analysis. Command-comma opens Settings.
Use the Board panel for notes, 3D views and additional VoiceOver controls.
The accessory panels still use SwiftUI. Settings controls automatic speech, optional music and reactions.
Rune groups captured pieces by kind for each side at the displayed ply. The
nine move symbols appear beside their meanings. Scroll below the legend for
captions, move quality and the recorded decision with position context.
The practice header shows whether commentary is off, captions only, offline
voice or paid cloud voice. Displayed position describes the board on screen.
The before and after labels refer to the recorded engine move, even after
the next human move. Use Board for detailed Procedure notes and explicit
per-game cloud voice setup. The bundler
checks packaged audio, calibration and nested signatures. Its ZIP verifier
checks the host architecture against the Rune library and runs an eight-ply
match between two copies of the bundled universal UCI engine.

## Verification

In a disposable Mac account play a timed local game through both first moves,
quit, resume in Rune and compare FEN, clocks and PGN. Continue through a
promotion and replay, then quit and resume in SwiftUI. Compare
the archive and settings. Check the reverse direction, invalid PGN, flag fall,
keyboard and VoiceOver, queuing during search and stopping a match.
CI enables Rune's release tooling only for the disposable test build.
It plays a local opening, sets known clock values on the resulting save,
checks that both clients resume the clock, tests contention in both directions
and forcibly terminates each owner before verifying restoration in Rune.
The standard ZIP also runs the launch and recovery checks without CLI automation.
The gameplay workflow captures the opening, restoration and a two-sided capture in feedback.png.
The practice.png render checks the offline voice label and position context
at 1024 × 640. These checks do not establish interactive
parity, audio quality, VoiceOver behavior or appearance on physical displays.
