//! Material plus simple positional terms. The same terms as the Swift engine's evaluation.

use crate::board::Board;
use crate::types::*;

/// Score from the side to move's point of view, in centipawns.
pub fn evaluate(b: &Board) -> i32 {
    let mut non_pawn = 0;
    for color in 0..2 {
        for kind in KNIGHT..=QUEEN {
            non_pawn += b.pieces[color * 6 + kind].count_ones() as i32 * VALUES[kind];
        }
    }
    let endgame = non_pawn <= 2600;
    let mut white = 0;
    for piece in 0..12 {
        let color = piece / 6;
        let kind = piece % 6;
        let mut bb = b.pieces[piece];
        let mut v = 0;
        while bb != 0 {
            let s = bb.trailing_zeros() as i32;
            bb &= bb - 1;
            let file = s & 7;
            let rank = s >> 3;
            let relative_rank = if color == WHITE { rank } else { 7 - rank };
            let centre = 7 - (2 * file - 7).abs().max((2 * rank - 7).abs()); // 0 edge ... 6 centre
            v += VALUES[kind];
            v += match kind {
                PAWN => {
                    relative_rank * if endgame { 12 } else { 4 }
                        + if !endgame && (file == 3 || file == 4) { relative_rank * 3 } else { 0 }
                }
                KNIGHT => centre * 5 - if relative_rank == 0 { 10 } else { 0 },
                BISHOP => centre * 3 - if relative_rank == 0 { 10 } else { 0 },
                ROOK => if relative_rank == 6 { 15 } else { 0 },
                QUEEN => centre,
                _ => {
                    if endgame {
                        centre * 6
                    } else if relative_rank == 0 && (file <= 2 || file >= 6) {
                        20
                    } else {
                        -centre * 4
                    }
                }
            };
        }
        white += if color == WHITE { v } else { -v };
    }
    if b.side == WHITE { white } else { -white }
}
