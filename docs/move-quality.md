# EPSILON-348 move quality v1

Only schedule and display feedback when enabled and local, or in post-game review.
Key results by game and ply with branch invalidation on rewind. A late result
may populate its own unchanged history row only.

Validate the move first. Exact verified opening membership gives Book without
an evaluation. Otherwise require at least two legal moves, complete root scores
from one engine at equal depth (minimum 3) and no missing or inconsistent data.
Use mover-relative integers (negate opponent-relative child scores). The native
implementation scores every legal root move at fixed depth 3 on one serial worker.
The engine chosen to play or analyze the game is independent.

Best includes raw ties. For remaining moves clamp each cp score to ±1000 and
map signed mate to ±1300 before subtracting played from best. The adjusted
loss isn't raw cp. Equal signed mates retain outcome even at different distances.

| Best | Played | Output |
|---|---|---|
| 0 | 0 | Best |
| 0 | −1 through −10 | Excellent |
| 0 | −11 through −30 | Good |
| 0 | −31 through −79 | Inaccuracy |
| 0 | −80 through −199 | Mistake |
| 0 | −200 or worse | Blunder |
| 1500 | 1100 | Excellent |
| −1100 | −1500 | Excellent |
| M3 | 900 | Blunder |
| 0 | −M2 | Blunder |
| 0 | 1 | suppress |

Override Best only with evidence. Great requires a nonnegative score and all
alternatives losing to forced mate. Brilliant requires a best quiet queen offer
with mate in two where every legal reply takes the queen and permits checkmate
on the next move. Test with `5r1k/6pp/7N/3Q4/8/8/8/K7 w - - 0 1`, `d5g8`.
Clients without proof omit these overrides. Executable fixtures live in
`engine/src/quality.rs`.

## Mac legend and audio (EPSILON-301)

Expand **Move quality legend** in Move History for all nine symbols, names and thresholds.
It uses the board symbols and colors, with text labels and explanations for
VoiceOver. Live badges use the fixed classifier above. Game Analysis uses its
own sensitivity settings. Neither badge counts nor best-move rate provide an
accuracy percentage when depth-4 calibration is unavailable.

In **Settings → Sound**, enable any combination
of music, laughter and applause. Move sounds, GM commentary, music, laughter and applause start enabled on a fresh install.
Use the move volume slider and **Preview move sound** to check the level. Previously saved choices, including disabled reactions, are preserved.
The shared volume and mute controls leave move effects and speech independent. Music loops during play
and stops on review, game end or window dismissal. Reactions require **Appearance
→ Live move evaluations**. Each committed casual move can react once, even if a reply or the game result arrives before classification. Competitive games, review, restoration, history refresh,
and replaying the same move after undo stay silent for reactions.

To check both cues, load the FEN above in two fresh local games. Play
`d5g8` for **!! Brilliant** and applause, then try `d5f7` from the starting
fixture for **?? Blunder** and laughter. Inspect the move list and both board
styles, navigate back and forward, toggle evaluations and try mute mid-clip.

### Audio source

Quiet Files is an original 32-second electric piano piece in eight bars.
The ending notes and delay wrap into the first bar. The laugh layers eight
synthetic voices with breath and vowel resonances. Applause layers 34
independently timed clap patterns. All three are original project material
under GPL-3.0-or-later, with no external samples or runtime downloads.
Run `python3 scripts/render_game_audio.py` from the repository root with
NumPy and SciPy to regenerate the mono 22,050 Hz 16-bit WAVs. The app uses
the existing ChessCore resource bundle. Swift tests decode each clip and the
Mac packaging script checks the ZIP against the signed app.


## Mac game feedback (EPSILON-537)

Each side lists the pieces it captured through the displayed ply. Scroll the
strip horizontally for long lists. A promoted pawn counts only if captured,
as the piece it became. Custom starting material never counts as a capture.

Under Engine reasoning, expand **Position around** the recorded move for the
static estimates before and after the reply. Positive centipawns favor White.
Classical search evaluates positions further down candidate lines. A positive
search score favors the mover, and Verification can compare choices only
when both scores were recorded before the search deadline. A book lookup skips that search. Neither
external nor neural choices imply a classical Procedure explanation.

For UI verification use the macOS Swift validation PR artifact
`macos-game-window`. Compare the first annotation control with the left
board edge at 960 and 1240 pixels. After Nxe5 Nxe5, White should show a
black pawn and Black a white knight. The timed fixture must have no speech.

The same artifact includes `reasoning-game.png` from an untimed game with
the computer playing Black and `reasoning-white-game.png` with the computer playing White. Each capture waits for a scored move
with both books off. Check the engine explanation in Engine Reasoning.

For UCI replies, the displayed score and continuation come from the line
whose first legal move matches the engine’s final choice, including promotion.
If no line matches, only the move is shown. Commentary never reads UCI lines
or scores aloud.

## Reviewing a game on Mac (EPSILON-301)

Open **Game Analysis** after play. Each row shows the played move and the
engine’s **Best** choice from the position before that move, even when they
match. Select a row to see the position after the move. **Key Moments** links
to the three largest losses labeled Mistake or Blunder. When available, the
engine explains its preferred move there.

Review compares adjacent depth-4 evaluations from the mover’s perspective.
An exact engine choice counts as zero loss even if the next search changes
the evaluation. For other moves, improvements count as zero and small losses
below the first threshold also receive Best. A missing or mate score on either
side leaves the move Unrated, with the recommendation still visible when available.

Choose **Analysis sensitivity** in Settings and **Re-analyze** to apply it.
Each threshold is inclusive, in pawns.

| Sensitivity | Inaccuracy | Mistake | Blunder |
| --- | ---: | ---: | ---: |
| Lenient | 0.40 | 0.80 | 2.00 |
| Standard | 0.25 | 0.60 | 1.50 |
| Strict | 0.15 | 0.40 | 1.00 |

These labels remain available without calibration. Separate White and Black
[accuracy estimates](accuracy-calibration.md#per-player-game-review) use
the recorded evaluations independently of the labels and require a matching
Epsilon calibration.
