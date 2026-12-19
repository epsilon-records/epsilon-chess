# macOS GUI and UX audit

Date: 2026-12-19. Scope: the SwiftUI/SceneKit Mac app at commit `b418caf`. Line numbers refer to that commit, and file names without a path are in `Sources/EpsilonChessApp/`.

**Method.** This is a source review plus the CI-captured screenshot in `docs/screenshots/macos-main.png`, done on Linux. Nobody drove the app, ran VoiceOver or profiled it on a Mac for this audit. Items marked *(check on a Mac)* depend on runtime behavior.

## Summary

The app already had a real menu bar, native Settings, system appearance support, a unified toolbar and off-main engine search. The main problems are:

1. ⌘N throws away a game in progress without asking.
2. New Game sat under Game, and File, Edit and Help lacked standard items and shortcuts.
3. Game Analysis uses 8–10 pt text.
4. Deleting saved items depends on a trackpad swipe.
5. An engine tournament locks the window until it ends.

This pull request addresses items 1 and 2, protects variation promotion and suspends game commands during note and voice editing.

## Findings

Status: **Fixed** means done in this pull request. **Open** means not changed.

### Critical

| # | Finding | Where | One-line fix | Status |
|---|---|---|---|---|
| C1 | New Game (⌘N, ⇧⌘N and the toolbar) replaces a game in progress with no confirmation. Opening a PGN or loading a FEN does ask. | `GameCommands.swift:41-45`, `GameModel.swift:1447`; compare `GameModel.swift:1191`, `ContentView.swift:12` | Ask through the existing replacement alert when a game is in progress. | Fixed |
| C2 | "Promote to Main Line" also replaces the game and restarts its clocks without asking. | `ContentView.swift:1493-1500`, `GameModel.swift:688` | Use the same replacement alert. | Fixed |

### Important: menus and shortcuts

| # | Finding | Where | One-line fix | Status |
|---|---|---|---|---|
| I1 | New Game commands were in Game, not File. | `GameCommands.swift:83-106` | Move them to the top of File. | Fixed |
| I2 | Saving a PGN had no shortcut, and "Import/Export" hid the usual Open/Save wording. | `GameCommands.swift:86-92` | Open PGN ⌘O, Save PGN ⌘S. | Fixed |
| I3 | Copy FEN and Copy PGN had no shortcuts. | `GameCommands.swift:100-103` | ⇧⌘C and ⌥⌘C. | Fixed |
| I4 | Move navigation had shortcuts but no menu items, so it was hard to discover. Resume Live Game was a button only. | `ContentView.swift:1093-1103`, `ContentView.swift:378` | Add them to Game. | Fixed |
| I5 | Help had only the system default item, and the bundle has no help book. | `GameCommands.swift:82`, `scripts/bundle-app.sh:53-71` | Link Help to the README controls; write a help book later. | Fixed (link) |
| I6 | ⌘N was also registered by the toolbar menu, whose context is never cleared while a sheet or promotion is open. | `GameCommands.swift:42-44`, `ContentView.swift:208` | Let File alone own the shortcut. | Fixed |
| I7 | ⌘Z does not take back a move, and there is no Redo. Take Back is ⌥⌘Z by a deliberate v0.2.0 choice and is off by default. | `GameCommands.swift:109`, `GameModel.swift:786`, `AppSettings.swift:171` | Decide on ⌘Z/⇧⌘Z; Redo needs new game-model code. | Open, owner decision |
| I8 | Confirm Move, Cancel Move and Cancel Premove are buttons only (Escape works with the board focused). | `ContentView.swift:526-541`, `BoardView.swift:314` | Add Game items enabled only when a move is pending. | Open |
| I9 | Position note, highlight, arrow and clear are single-key board commands with no menu items. | `BoardView.swift:291-301` | Publish board actions to an Annotate submenu. | Fixed |
| I10 | Commentary voice and its Stop button are in the window only. | `CommentaryBar.swift:12-25` | Add a Game > Commentary submenu. | Open |
| I11 | Menu commands stay live behind the position-note alert and the voice popover. | `BoardView.swift:239`, `CommentaryBar.swift:21`, `ContentView.swift:467` | Include both in the "dialog open" state. | Fixed |

### Important: everything else

| # | Finding | Where | One-line fix | Status |
|---|---|---|---|---|
| I12 | Game Analysis text is fixed at 8–10 pt. | `ContentView.swift:1685-1861` | Use semantic styles no smaller than `.caption`. | Open |
| I13 | Library games, variations and repertoire entries can be deleted only by a swipe. There is no Delete key, context-menu item, confirmation or undo. | `ContentView.swift:1267`, `:1506`, `:1618` | Add context menus, the Delete key and a confirmation. | Open |
| I14 | A running tournament disables Done and blocks dismissal, so the game window is unusable for the whole match. | `EngineTournamentView.swift:218-220`, `:235` | Move it to its own window. | Open |
| I15 | Hint shows no progress, cannot be cancelled, and repeated presses start overlapping searches. | `GameModel.swift:1606-1616` | Track one hint task, show progress and disable while running. | Open |
| I16 | If an engine returns no move in a normal game, thinking ends with no error or retry. The status stays "Computer to move." | `GameModel.swift:1699-1705` | Show an error with Retry. | Open |
| I17 | PGN files are read and parsed on the main thread, with no progress and no size check in the app. | `ContentView.swift:316`, `GameModel.swift:1203-1209` | Read and parse off the main actor, then confirm and load. | Open |
| I18 | PGN files must be UTF-8; older Latin-1 files fail. | `ContentView.swift:316` | Fall back to Latin-1. | Open |
| I19 | The app cannot open `.pgn` files from Finder or by drag and drop, and has no Open Recent. | `scripts/bundle-app.sh:53-71`, `EpsilonChessApp.swift:32` | Declare the PGN document type and handle opened URLs and drops. | Open |
| I20 | Spoken commentary starts by itself on first use. Its switch is in Settings > Game, separate from Voice settings. | `ContentView.swift:71`, `GameAudio.swift:136`, `CommentaryBar.swift:33` | Default it off or ask once, and keep one place for voice settings. | Open, owner decision |
| I21 | The main window has one scene, so closing it (⌘W) should quit the app. *(check on a Mac)* | `EpsilonChessApp.swift:32` | Confirm this is wanted, or keep the app running and reopen from the Dock. | Open, owner decision |
| I22 | Settings > Game holds time controls, sound, commentary, move entry, analysis thresholds and the opening book in one long form. | `SettingsView.swift:69-143` | Split into Game, Sound, Analysis and Engine tabs. | Open |
| I23 | Restore Defaults and Reset Learned Opening Book act at once. | `SettingsView.swift:132`, `:139` | Confirm both. | Open |

### Polish

| # | Finding | Where | One-line fix | Status |
|---|---|---|---|---|
| P1 | 59 fixed font sizes in `ContentView.swift` ignore system text styles. | `ContentView.swift:356`, `:958-1023`, `:1080` | Replace them with semantic styles. | Open |
| P2 | Three sheets draw their own title and Done button; others use a navigation toolbar. | `EngineTournamentView.swift:194`, `EngineGalleryView.swift:130`, `PracticeView.swift:19-27` | Use one sheet pattern. | Open |
| P3 | Replacement uses a blocking app-modal alert while Resign uses a window dialog. | `ContentView.swift:14-19`, `:230` | Use window dialogs for both. | Open |
| P4 | The move-quality legend takes the top of Move History even before the first move. | `ContentView.swift:1091`, `MoveLegend.swift:57` | Collapse it behind the existing disclosure. | Open |
| P5 | In review, two Resume Live Game buttons appear together. | `ContentView.swift:378`, `:1102` | Keep one. | Open |
| P6 | Errors share the title "Could Not Complete Operation". | `ContentView.swift:322` | Name the operation and suggest a next step. | Open |
| P7 | "Inaccuracy" is yellow text, which is weak on a light background. | `ContentView.swift:1837` | Use the darker legend colors. | Open |
| P8 | The sheet opened by "Opening Explorer" is titled "Analysis Variations". | `GameCommands.swift:142`, `ContentView.swift:1524` | Use one name. | Open |
| P9 | "Ply" and "cp" are used without explanation in the main window. | `ContentView.swift:1082`, `:942`, `GameModel.swift:833` | Say "move" and "pawns". | Open |
| P10 | The current game is encoded and saved on the main thread every second while a clock runs. | `GameModel.swift:1079` | Save on moves and on quit, with a less frequent checkpoint. | Open |
| P11 | The library (up to 400 PGNs) lives in UserDefaults and is decoded on the main thread at launch. | `GameModel.swift:323`, `:354`, `:496` | Move it to a file loaded in the background. | Open |
| P12 | The 3D board removes and rebuilds every piece on each move, which may cost frames. *(check on a Mac)* | `SceneKitBoardView.swift:200-232` | Move existing nodes and reuse geometry. | Open |
| P13 | Tournament output grows without limit in one text view. | `EngineTournamentView.swift:138`, `:226` | Keep the last few thousand lines. | Open |
| P14 | Cinematic and isometric views have no Reset Camera command. | `SceneKitBoardView.swift:136` | Add one under View. | Open |

## What already works well

- Engine play, hints, draw replies and analysis search off the main actor (`GameModel.swift:1134`, `:1540`, `:1612`, `:1725`). Game Analysis has progress and Stop.
- Light, Dark and System appearance, system bar materials, SF Symbols and Reduce Motion support.
- Standard Settings scene with ⌘, and native full screen.
- The board is usable from the keyboard and labels each square for VoiceOver (`BoardView.swift:275-319`, `:664`).
- The library, repertoire and search screens have clear empty states.

## Shortcut conflicts

None of the app shortcuts use a system-reserved or standard Edit key. A unit test now checks this and checks for duplicates. Known overlaps are ⌥⌘C and ⌥⌘F, which mean Copy Style and Find and Replace in text apps. This app offers neither. All four history shortcuts pass the original key event to AppKit when a text editor has focus. Only the Game menu registers those shortcuts.

## Recommended menu bar

Items marked † are recommended but not in this pull request.

```text
Epsilon Chess   About · Settings… ⌘, · Services · Hide ⌘H · Quit ⌘Q
File            New Game as White ⌘N · New Game as Black ⇧⌘N · New Two-Player Game
                Open PGN… ⌘O · Open Recent† · Load FEN Position… · Game Library…
                Save PGN… ⌘S · Save FEN… · Share ▸ · Print…† ⌘P · Close ⌘W
Edit            Undo/Redo (text) · Cut/Copy/Paste · Copy PGN ⌥⌘C · Paste PGN · Copy FEN ⇧⌘C
View            Flip Board ⌥⌘F · Board Perspective ▸ · Reset Camera† · Show Coordinates†
                Show Legal Moves† · Enter Full Screen
Game            Computer vs Computer… · Board Editor… · Time Control ▸
                Take Back Move ⌥⌘Z · Claim Draw ▸ · Offer Draw · Resign… ⌥⌘R · Stop Match
                Starting Position ⌥⌘← · Previous Move ⌘← · Next Move ⌘→ · Latest Position ⌥⌘→
                Resume Live Game · Confirm/Cancel Move† · Annotate ▸† · Commentary ▸†
                Compare Engines… · Chess Practice… · Engine Tournament… · Engine Gallery…
Analysis        Hint ⇧⌘H · Analyze Game… ⇧⌘A · Opening Explorer… · Repertoire…
Window          standard items · Engine Tournament†
Help            Epsilon Chess Help
```

## Owner decisions

1. **I7:** should ⌘Z take back a move, and should Redo exist? Recommended: yes to both, once Redo is built.
2. **I20:** should spoken commentary be off until the player turns it on? Recommended: yes.
3. **I21:** should closing the window quit the app?
4. **I5:** is the GitHub README the right Help destination until a help book exists?
