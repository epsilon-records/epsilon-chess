# Timeout, resignation and historical games

The Rust game record checks for an existing result first. For a live game,
flag fall and resignation use the same test for whether the opponent could
mate with cooperation. A lone knight can use an opposing blocker. In
`k1n5/2K5/8/3N4/8/8/8/8 b - - 0 1`, Black can play Na7 and allow Nb6#.
A forced-win tablebase draw alone cannot rule out such a sequence.

The material test rules out a bare king and minor pieces without suitable
blockers. Two additional checks can rule out mate even with material present.

* When only one move is legal, recheck material after that move. For example,
  in `kR6/8/1K6/8/8/8/8/8 b - - 0 1` Black must capture the rook.
* When only kings and pawns remain, check for a sealed wall. Every pawn must
  be blocked by another pawn with no pawn captures or en passant target.
  Each king must be unable to reach any enemy pawn even if the opposing king
  is removed. The fixed pawn attacks then permanently constrain both kings.

These checks apply to the directional adjudication query. Automatic game
termination and search have separate draw tests. Longer forced lines, other
fortresses and positions where every alternative leads to a draw may still
be scored as wins on time or resignation. A positive answer does not prove a
legal mating sequence exists.

## Replay

An untagged PGN score without a known cause stays a recorded score. Explicit
EpsilonAdjudication tags and recognized local archive reasons must agree with
each other, the replayed position and the recorded score. Old generic match
timeouts use the score to distinguish a draw from a loss. If verification
fails, the app reports the conflict before replacing the current game. The
original library entry remains available for inspection or export. No rating
or stored result is migrated. Revalidate affected samples before comparing
calibrations across rules versions.
