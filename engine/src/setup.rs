//! Static consistency checks for positions from outside, run before moves are generated.
//!
//! [`Board::from_fen`] accepts anything it can represent. The checks here are stricter and also
//! reject positions that no legal move could have produced, such as impossible double checks.
//! They do not attempt to prove that a position is reachable from the standard starting
//! position.
//!
//! [`validate`] is for editors and also insists on a canonical FEN. [`playable`] is for programs,
//! which often leave out the counters, and only checks the position.

use crate::{attacks, types::*, Board};

/// The complaint about an inconsistent en passant square.
const EN_PASSANT: &str =
    "En passant needs a double pawn push, empty origin and target, and zero halfmove clock.";

/// Checks that `fen` describes a plausible position, with an explanation suitable for display.
///
/// # Errors
///
/// Returns a sentence for the user when the FEN is malformed or not in canonical form, or when
/// its pawns, promoted pieces, castling rights, checks or en passant square are inconsistent.
pub fn validate(fen: &str) -> Result<(), String> {
    let b = Board::from_fen(fen).map_err(|e| e.0)?;
    // The general FEN reader defaults unparseable counters. Require an
    // exact round trip so out-of-range values cannot silently reset.
    if b.to_fen() != fen || b.fullmove == 0 {
        return Err("Check the FEN fields and move counters.".into());
    }
    // The double push has just reset the clock. Programs that keep a wrong clock do no harm, so
    // only the editor insists on this.
    let stale_clock = b.en_passant >= 0 && b.halfmove != 0;
    check(b)?;
    if stale_clock {
        return Err(EN_PASSANT.into());
    }
    Ok(())
}

/// Parses a FEN from outside and refuses an impossible position. Unlike [`validate`], it accepts
/// every spelling that [`Board::from_fen`] accepts.
///
/// # Errors
///
/// Returns the reason in words when the FEN is malformed or its position is impossible.
pub(crate) fn playable(fen: &str) -> Result<Board, String> {
    let b = Board::from_fen(fen).map_err(|e| e.0)?;
    check(b.clone())?;
    Ok(b)
}

/// The rules shared by [`validate`] and [`playable`]. A position that passes, and every position
/// reached from it by legal moves, is safe for move generation and search. The board is taken by
/// value because the last rule takes a move back on it.
fn check(mut b: Board) -> Result<(), String> {
    for (color, name) in [(WHITE, "White"), (BLACK, "Black")] {
        let base = color * 6;
        // The first and last ranks: a pawn never stands behind its start and promotes on
        // arrival.
        let pawns = b.pieces[base + PAWN];
        if pawns & 0xff00_0000_0000_00ff != 0 {
            return Err("Pawns cannot be on rank 1 or 8.".into());
        }
        // Pieces beyond the starting set must be promoted pawns, so each one uses up one of the
        // eight pawns. Bishops are counted per square color because a side starts with one on
        // each.
        let extra = |kind: usize, limit| b.pieces[base + kind].count_ones().saturating_sub(limit);
        let bishops = b.pieces[base + BISHOP];
        let promoted = extra(QUEEN, 1)
            + extra(ROOK, 2)
            + extra(KNIGHT, 2)
            // The two masks select the light squares and the dark squares.
            + [0x55aa_55aa_55aa_55aa, 0xaa55_aa55_aa55_aa55]
                .iter()
                .map(|mask| (bishops & mask).count_ones().saturating_sub(1))
                .sum::<u32>();
        if pawns.count_ones() + promoted > 8 {
            return Err(format!("{name} has too many pawns or promoted pieces."));
        }
        // A castling right requires that the king and that rook never moved, so both must be at
        // home. Bits 1 and 2 are White's kingside and queenside rights, and Black's are 4 and 8.
        let home = color * 56;
        for (flag, file, wing) in [(1, 7, "kingside"), (2, 0, "queenside")] {
            if b.castling & (flag << (2 * color)) != 0
                && (b.king_square(color) != home + 4
                    || b.mailbox[home + file] as usize != base + ROOK)
            {
                return Err(format!(
                    "Restore the {name} king and {wing} rook or clear that castling right."
                ));
            }
        }
    }
    if b.left_king_in_check() {
        return Err(
            "The side that just moved cannot be in check. Check the kings or change turns.".into(),
        );
    }
    // Collect every piece that checks the side to move. Attack sets are symmetric, so looking
    // outwards from the king finds the attackers.
    let king = b.king_square(b.side);
    let enemy = (1 - b.side) * 6;
    let pawns = attacks::PAWN_ATTACKS[b.side][king] & b.pieces[enemy + PAWN];
    let knights = attacks::KNIGHT[king] & b.pieces[enemy + KNIGHT];
    let diagonal =
        attacks::bishop(king, b.occupied()) & (b.pieces[enemy + BISHOP] | b.pieces[enemy + QUEEN]);
    let straight =
        attacks::rook(king, b.occupied()) & (b.pieces[enemy + ROOK] | b.pieces[enemy + QUEEN]);
    // Opposite rays through the king cannot both have opened on the
    // last move. Keep intersecting lines available for discovered checks.
    let opposed = |pair: Bitboard, rays: fn(usize, Bitboard) -> Bitboard| {
        pair.count_ones() == 2 && rays(pair.trailing_zeros() as usize, 0) & pair != 0
    };
    // One move gives check with the moved piece, with a line it uncovers, or with both. That
    // allows at most two checkers, of which at most one is a pawn or knight.
    if opposed(straight, attacks::rook)
        || opposed(diagonal, attacks::bishop)
        || (pawns | knights).count_ones() > 1
        || (pawns | knights | diagonal | straight).count_ones() > 2
    {
        return Err("The last move cannot have produced this combination of checks.".into());
    }
    // The en passant target is the square the pawn skipped. The pawn itself is one step beyond
    // it and its origin is one step behind it.
    if b.en_passant >= 0 {
        let target = b.en_passant as usize;
        let (rank, from, to) = if b.side == WHITE {
            // `wrapping_sub` keeps a nonsense target from panicking here. The rank test below
            // rejects it before the wrapped value is used as an index.
            (5, target + 8, target.wrapping_sub(8))
        } else {
            (2, target.wrapping_sub(8), target + 8)
        };
        let pawn = (enemy + PAWN) as u8;
        if target / 8 != rank
            || b.mailbox[target] != NO_PIECE
            || b.mailbox[from] != NO_PIECE
            || b.mailbox[to] != pawn
        {
            return Err(EN_PASSANT.into());
        }
        // FEN records the push even if no opposing pawn can capture. Take the push back: the
        // side to move cannot already have been in check while its opponent was still to move.
        b.clear(to);
        b.set(from, pawn);
        if b.in_check() {
            return Err("The king was already in check before that double pawn push.".into());
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    /// Counters saturate at `u16::MAX`, and undo must restore the exact earlier values.
    #[test]
    fn editor_reopens_maximum_move_and_undo_restores_counters() {
        let start = "7k/8/8/8/8/8/8/R6K b - - 0 65534";
        let mut game = crate::Game::new(start).unwrap();
        assert!(game.play_uci("h8g8"));
        let next = game.current().to_fen();
        assert_eq!(next, "6k1/8/8/8/8/8/8/R6K w - - 1 65535");
        assert_eq!(validate(&next), Ok(()));
        game.undo();
        assert_eq!(game.current().to_fen(), start);
        assert_eq!(validate(start), Ok(()));
    }

    /// Out-of-range counters must be rejected rather than silently replaced by defaults.
    #[test]
    fn editor_counter_bounds() {
        let fen = |counters: &str| format!("7k/8/8/8/8/8/8/R6K b - - {counters}");
        for counters in ["0 1", "65535 1", "0 65535", "65535 65535"] {
            assert_eq!(validate(&fen(counters)), Ok(()), "{counters}");
        }
        for counters in ["-1 1", "0 0", "0 -1", "65536 1", "0 65536"] {
            assert!(validate(&fen(counters)).is_err(), "{counters}");
        }
    }

    /// Two checkers on one line through the king are impossible, but a genuine discovered
    /// double check is accepted.
    #[test]
    fn double_checks() {
        for fen in [
            "k3r3/8/8/8/4K3/8/8/4r3 w - - 0 42",
            "k7/8/8/8/r3K2q/8/8/8 w - - 0 42",
            "k7/1b6/8/8/4K3/8/8/7b w - - 0 42",
        ] {
            assert!(validate(fen).is_err(), "{fen}");
        }
        // ...Bb4+ uncovers the e-file rook and checks along b4-e1.
        let mut game = crate::Game::new("k3r3/4b3/8/8/8/8/8/4K3 b - - 0 41").unwrap();
        assert!(game.play_uci("e7b4"));
        assert_eq!(validate(&game.current().to_fen()), Ok(()));
    }

    /// One accepted or rejected example per rule in [`validate`].
    #[test]
    fn editor_positions() {
        for fen in [
            crate::START_FEN,
            "4k3/8/8/4p3/8/8/8/4K3 w - e6 0 2",
            "4k3/8/8/8/4P3/8/8/4K3 b - e3 0 1",
            "4k3/8/8/8/8/8/4r3/4K3 w - - 0 1",
        ] {
            assert_eq!(validate(fen), Ok(()), "{fen}");
        }
        for fen in [
            "8/8/8/8/8/8/8/8 w - - 0 1",
            "4k3/8/8/8/8/8/8/P3K3 w - - 0 1",
            "4k3/8/8/8/8/8/8/4K3 w K - 0 1",
            "8/8/8/8/8/8/4k3/4K3 b - - 0 1",
            "4k3/4R3/8/8/8/8/8/4K3 w - - 0 1",
            "4k3/8/8/8/8/8/8/4K3 w - e6 0 1",
            "4k3/4n3/8/4p3/8/8/8/4K3 w - e6 0 2",
            "4k3/8/8/4p3/8/8/8/4K3 w - e6 1 2",
            "4k3/8/8/4p3/8/8/8/4K3 b - e6 0 2",
            "4k3/8/8/4p3/8/8/8/4K3 b - a1 0 2",
            "4k3/8/8/8/8/8/PPPPPPPP/QQ2K3 w - - 0 1",
        ] {
            assert!(validate(fen).is_err(), "{fen}");
        }
    }
}
