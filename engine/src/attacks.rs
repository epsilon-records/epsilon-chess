//! Attack tables, computed at compile time. Sliding pieces use ray lookups with the first
//! blocker.
//!
//! Knights, kings and pawns ("leapers") attack a fixed set of squares, so one table entry per
//! square is the whole answer. Bishops, rooks and queens ("sliders") stop at the first occupied
//! square in each direction. For them the tables hold full rays on an empty board, and `ray`
//! cuts a ray at its nearest blocker.
//!
//! Attack sets include squares held by either color. Callers mask out their own pieces when
//! they generate moves, and keep them when they ask which pieces are defended.

use crate::types::*;

/// Knight steps as (file, rank) offsets.
const KNIGHT_DELTAS: [(i32, i32); 8] = [
    (1, 2),
    (2, 1),
    (2, -1),
    (1, -2),
    (-1, -2),
    (-2, -1),
    (-2, 1),
    (-1, 2),
];
/// King steps as (file, rank) offsets.
const KING_DELTAS: [(i32, i32); 8] = [
    (1, 0),
    (1, 1),
    (0, 1),
    (-1, 1),
    (-1, 0),
    (-1, -1),
    (0, -1),
    (1, -1),
];
/// Slider directions as (file, rank) offsets: N, E, NE, NW, then S, W, SE, SW.
///
/// The order matters. Along the first four the square index increases and along the last four
/// it decreases, which tells `ray` which end of a blocker set is nearest.
const DIRECTIONS: [(i32, i32); 8] = [
    (0, 1),
    (1, 0),
    (1, 1),
    (-1, 1),
    (0, -1),
    (-1, 0),
    (1, -1),
    (-1, -1),
];

/// The squares reached from `s` by the given steps, dropping those that leave the board.
///
/// File and rank are computed separately so that a step off the h-file cannot wrap around to
/// the a-file of the next rank. `while` loops are used because `for` is not available in `const fn`.
const fn leaper(s: usize, deltas: &[(i32, i32)]) -> Bitboard {
    let mut b = 0u64;
    let mut i = 0;
    while i < deltas.len() {
        let f = (s & 7) as i32 + deltas[i].0;
        let r = (s >> 3) as i32 + deltas[i].1;
        if f >= 0 && f < 8 && r >= 0 && r < 8 {
            b |= 1u64 << (r * 8 + f);
        }
        i += 1;
    }
    b
}

/// Tabulates [`leaper`] for all 64 squares.
const fn leaper_table(deltas: &[(i32, i32)]) -> [Bitboard; 64] {
    let mut t = [0u64; 64];
    let mut s = 0;
    while s < 64 {
        t[s] = leaper(s, deltas);
        s += 1;
    }
    t
}

/// `KNIGHT[square]`: squares a knight on that square attacks. In this module the name shadows
/// the piece-kind constant of the same name from [`crate::types`].
pub static KNIGHT: [Bitboard; 64] = leaper_table(&KNIGHT_DELTAS);
/// `KING_ATTACKS[square]`: the up to eight squares next to that square.
pub static KING_ATTACKS: [Bitboard; 64] = leaper_table(&KING_DELTAS);
/// `PAWN_ATTACKS[color][square]`: squares a pawn of that color on that square attacks.
///
/// Pawns capture diagonally forward, so the table depends on color. It also works in reverse:
/// the white pawns that attack `s` stand on `PAWN_ATTACKS[BLACK][s]`.
pub static PAWN_ATTACKS: [[Bitboard; 64]; 2] = [
    leaper_table(&[(-1, 1), (1, 1)]),
    leaper_table(&[(-1, -1), (1, -1)]),
];

/// Builds the rays: for each direction and square, all squares beyond it up to the board edge.
const fn ray_table() -> [[Bitboard; 64]; 8] {
    let mut t = [[0u64; 64]; 8];
    let mut d = 0;
    while d < 8 {
        let mut s = 0;
        while s < 64 {
            let mut b = 0u64;
            let mut f = (s & 7) as i32 + DIRECTIONS[d].0;
            let mut r = (s >> 3) as i32 + DIRECTIONS[d].1;
            while f >= 0 && f < 8 && r >= 0 && r < 8 {
                b |= 1u64 << (r * 8 + f);
                f += DIRECTIONS[d].0;
                r += DIRECTIONS[d].1;
            }
            t[d][s] = b;
            s += 1;
        }
        d += 1;
    }
    t
}

/// `RAYS[direction][square]`, excluding the square itself.
static RAYS: [[Bitboard; 64]; 8] = ray_table();

/// Squares a slider on `s` sees in direction `d`, up to and including the first occupied
/// square.
#[inline(always)]
fn ray(d: usize, s: usize, occupied: Bitboard) -> Bitboard {
    let r = RAYS[d][s];
    let blockers = r & occupied;
    if blockers == 0 {
        return r;
    }
    // The nearest blocker is the lowest set bit on an increasing ray and the highest set bit on
    // a decreasing one.
    let first = if d < 4 {
        blockers.trailing_zeros()
    } else {
        63 - blockers.leading_zeros()
    } as usize;
    // Everything beyond the blocker lies on the blocker's own ray in the same direction, so XOR
    // removes exactly that part and leaves the blocker as a possible capture.
    r ^ RAYS[d][first]
}

/// Squares a rook on `s` attacks when the squares in `occupied` are taken.
#[inline(always)]
pub fn rook(s: usize, occupied: Bitboard) -> Bitboard {
    ray(0, s, occupied) | ray(1, s, occupied) | ray(4, s, occupied) | ray(5, s, occupied)
}

/// Squares a bishop on `s` attacks when the squares in `occupied` are taken. A queen attacks
/// the union of [`rook`] and [`bishop`].
#[inline(always)]
pub fn bishop(s: usize, occupied: Bitboard) -> Bitboard {
    ray(2, s, occupied) | ray(3, s, occupied) | ray(6, s, occupied) | ray(7, s, occupied)
}
