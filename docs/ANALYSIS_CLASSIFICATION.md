# Move classification sensitivity

Epsilon Chess classifies a move by the estimated centipawn loss between the engine's evaluation before the move and the evaluation of the resulting position. The setting controls the thresholds:

| Sensitivity | Inaccuracy | Mistake | Blunder |
|---|---:|---:|---:|
| Lenient | 0.40 pawns | 0.80 pawns | 2.00 pawns |
| Standard | 0.25 pawns | 0.60 pawns | 1.50 pawns |
| Strict | 0.15 pawns | 0.40 pawns | 1.00 pawns |

Loss below the inaccuracy threshold is labelled Best. Losses below the next thresholds are labelled Inaccuracy and Mistake; larger losses are labelled Blunder.

These labels are approximate engine estimates, not an official accuracy score. Mate evaluations, missing evaluations, and positions that cannot be compared numerically are left Unrated. If analysis cannot produce a required position evaluation, the analysis reports an error instead of assigning a label.
