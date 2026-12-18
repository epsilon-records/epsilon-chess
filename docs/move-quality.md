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

Open **Move History → Move quality legend** in the game or analysis window.
It uses the board symbols and colors, with text labels and explanations for
VoiceOver. Live badges use the fixed classifier above. Game Analysis uses its
own sensitivity settings. Neither badge counts nor best-move rate provide an
accuracy percentage when depth-4 calibration is unavailable.

In **Settings → Game → Soundtrack and reactions**, enable any combination
of music, laughter and applause. All three default off, share a volume slider
and mute switch, and leave existing move sounds alone. Music loops during play
and stops on review, game end or window dismissal. Reactions require **Appearance
→ Live move evaluations**. Only a fresh classification for the latest committed
casual move can play. Competitive games, review, restoration, history refresh,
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
