//! On-demand square control and legal destinations, for position explanations.
//!
//! "Control" is geometric: a piece controls every square it attacks, even if a pin would stop
//! it from moving there, because it still keeps the enemy king off. Legal destinations are
//! listed separately. This is computed only when asked for and is never part of the search. See
//! `docs/square-control.md`.

use crate::board::Board;
use crate::rules::{BISHOP_DIRS, ROOK_DIRS};
use crate::types::*;

/// What one side attacks and defends.
#[derive(Debug, PartialEq, Eq)]
pub struct SideControl {
    /// Source squares by target, including absolutely pinned pieces.
    pub attackers: [Bitboard; 64],
    /// Number of attackers per target square.
    pub attacks: [u32; 64],
    /// Attack count on friendly occupants, zero elsewhere.
    pub defenses: [u32; 64],
    /// Union of controlled targets, counting each square once.
    pub covered: Bitboard,
    /// Friendly sources pinned to their own king by an enemy slider.
    pub pinned: Bitboard,
}

/// Control of the whole board by both sides.
#[derive(Debug, PartialEq, Eq)]
pub struct SquareControl {
    /// Indexed by WHITE and BLACK.
    pub sides: [SideControl; 2],
    /// Squares controlled by both sides.
    pub contested: Bitboard,
    /// The side to move, [`WHITE`] or [`BLACK`].
    pub side_to_move: usize,
    /// Distinct legal origins by destination for the side to move only.
    pub legal_sources: [Bitboard; 64],
}

impl Board {
    /// Explains the current position without changing it or running a search.
    pub fn square_control(&self) -> SquareControl {
        let sides = std::array::from_fn(|color| {
            let attackers = std::array::from_fn(|s| self.attackers_bb(s, color));
            let attacks = attackers.map(u64::count_ones);
            let mut covered = 0;
            let defenses = std::array::from_fn(|s| {
                // `covered` is filled in as a side effect while the defenses are worked out.
                if attacks[s] != 0 {
                    covered |= bit(s);
                }
                if self.by_color[color] & bit(s) != 0 {
                    attacks[s]
                } else {
                    0
                }
            });
            SideControl {
                attackers,
                attacks,
                defenses,
                covered,
                pinned: self.absolute_pins(color),
            }
        });
        let mut legal_sources = [0; 64];
        for m in self.clone().legal_moves() {
            legal_sources[m.to()] |= bit(m.from());
        }
        SquareControl {
            contested: sides[WHITE].covered & sides[BLACK].covered,
            sides,
            side_to_move: self.side,
            legal_sources,
        }
    }

    /// The pieces of `color` that shield their own king from an enemy slider.
    ///
    /// Looks along each line from the king: a friendly piece first and a matching enemy slider
    /// directly behind it make a pin.
    fn absolute_pins(&self, color: usize) -> Bitboard {
        let king = self.king_square(color);
        let mut pinned = 0;
        for (dirs, slider) in [(ROOK_DIRS, ROOK), (BISHOP_DIRS, BISHOP)] {
            let enemy = (1 - color) * 6;
            let pinners = self.pieces[enemy + slider] | self.pieces[enemy + QUEEN];
            for (df, dr) in dirs {
                let Some(first) = self.first_piece(king, df, dr) else {
                    continue;
                };
                if self.by_color[color] & bit(first) == 0 {
                    continue;
                }
                if let Some(second) = self.first_piece(first, df, dr) {
                    if pinners & bit(second) != 0 {
                        pinned |= bit(first);
                    }
                }
            }
        }
        pinned
    }
}
