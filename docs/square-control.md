# Reading square control

Call `Board::square_control()` on demand. Arrays and bitboards use a1 = 0 through h8 = 63. This native snapshot can explain a square without invoking Procedure, evaluation or search.

For each color and target s:

* `attackers[s]` is the source mask from `Board::attackers_bb`. Pawns attack forward diagonals even when empty. Sliding rays include their first blocker and stop there. Kings cover adjacent squares even when moving there would be illegal.
* `attacks[s] = popcount(attackers[s])`. On a friendly occupant `defenses[s] = attacks[s]`, otherwise zero. Defense is a subset of control and should never be added to it.
* `covered` contains every s with positive attack count. Its population count gives unique coverage. `contested = white.covered & black.covered`, including occupied targets.
* `attackers[s] & pinned` identifies sources between their king and a matching enemy slider with no other intervening piece. Procedure also discusses relative pins to valuable pieces. Only king pins qualify here.

For the side to move, `legal_sources[s]` collects origins of generated legal moves ending at s. Promotions sharing an origin count once. A pinned slider may move along its pin. Pawn pushes may be legal without attacking the destination. Legal moves can still lose material. The snapshot makes no prediction about replies or game history.

## Worked example

`k3r3/8/8/2p5/8/2P5/4N3/4K3 w - - 0 1`

White's c3 pawn and e2 knight both attack d4. Black's c5 pawn attacks it too. The counts are 2 and 1, so d4 contributes one square to each side's coverage and one to contested coverage. Both defense counts are zero because d4 is empty. White has zero legal sources for d4. The pawn needs a capture and moving the knight exposes the e1 king to the e8 rook. On e2 the white king contributes one defense, while the black rook contributes one attack.
