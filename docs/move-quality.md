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
