//! Attack tables, computed at compile time. Sliding pieces use ray lookups with the first blocker.

use crate::types::*;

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
/// N, E, NE, NW (square index increases along the ray), then S, W, SE, SW (decreases).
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

const fn leaper_table(deltas: &[(i32, i32)]) -> [Bitboard; 64] {
    let mut t = [0u64; 64];
    let mut s = 0;
    while s < 64 {
        t[s] = leaper(s, deltas);
        s += 1;
    }
    t
}

pub static KNIGHT: [Bitboard; 64] = leaper_table(&KNIGHT_DELTAS);
pub static KING_ATTACKS: [Bitboard; 64] = leaper_table(&KING_DELTAS);
/// PAWN_ATTACKS[color][square]: squares a pawn of that color on that square attacks.
pub static PAWN_ATTACKS: [[Bitboard; 64]; 2] = [
    leaper_table(&[(-1, 1), (1, 1)]),
    leaper_table(&[(-1, -1), (1, -1)]),
];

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

static RAYS: [[Bitboard; 64]; 8] = ray_table();

#[inline(always)]
fn ray(d: usize, s: usize, occupied: Bitboard) -> Bitboard {
    let r = RAYS[d][s];
    let blockers = r & occupied;
    if blockers == 0 {
        return r;
    }
    let first = if d < 4 {
        blockers.trailing_zeros()
    } else {
        63 - blockers.leading_zeros()
    } as usize;
    r ^ RAYS[d][first]
}

#[inline(always)]
pub fn rook(s: usize, occupied: Bitboard) -> Bitboard {
    ray(0, s, occupied) | ray(1, s, occupied) | ray(4, s, occupied) | ray(5, s, occupied)
}

#[inline(always)]
pub fn bishop(s: usize, occupied: Bitboard) -> Bitboard {
    ray(2, s, occupied) | ray(3, s, occupied) | ray(6, s, occupied) | ray(7, s, occupied)
}
