//! Static consistency for editor drafts, before generating moves. This does
//! not attempt to prove reachability from the standard starting position.
use crate::{attacks, types::*, Board};

pub(crate) fn validate(fen: &str) -> Result<(), String> {
    let mut b = Board::from_fen(fen).map_err(|e| e.0)?;
    // The general FEN reader defaults unparseable counters. Require an
    // exact round trip so out-of-range values cannot silently reset.
    if b.to_fen() != fen || b.fullmove == 0 {
        return Err("Check the FEN fields and move counters.".into());
    }
    for (color, name) in [(WHITE, "White"), (BLACK, "Black")] {
        let base = color * 6;
        let pawns = b.pieces[base + PAWN];
        if pawns & 0xff00_0000_0000_00ff != 0 {
            return Err("Pawns cannot be on rank 1 or 8.".into());
        }
        let extra = |kind: usize, limit| b.pieces[base + kind].count_ones().saturating_sub(limit);
        let bishops = b.pieces[base + BISHOP];
        let promoted = extra(QUEEN, 1)
            + extra(ROOK, 2)
            + extra(KNIGHT, 2)
            + [0x55aa_55aa_55aa_55aa, 0xaa55_aa55_aa55_aa55]
                .iter()
                .map(|mask| (bishops & mask).count_ones().saturating_sub(1))
                .sum::<u32>();
        if pawns.count_ones() + promoted > 8 {
            return Err(format!("{name} has too many pawns or promoted pieces."));
        }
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
    if opposed(straight, attacks::rook)
        || opposed(diagonal, attacks::bishop)
        || (pawns | knights).count_ones() > 1
        || (pawns | knights | diagonal | straight).count_ones() > 2
    {
        return Err("The last move cannot have produced this combination of checks.".into());
    }
    if b.en_passant >= 0 {
        let target = b.en_passant as usize;
        let (rank, from, to) = if b.side == WHITE {
            (5, target + 8, target.wrapping_sub(8))
        } else {
            (2, target.wrapping_sub(8), target + 8)
        };
        let pawn = (enemy + PAWN) as u8;
        if target / 8 != rank
            || b.halfmove != 0
            || b.mailbox[target] != NO_PIECE
            || b.mailbox[from] != NO_PIECE
            || b.mailbox[to] != pawn
        {
            return Err("En passant needs a double pawn push, empty origin and target, and zero halfmove clock.".into());
        }
        // FEN records the push even if no opposing pawn can capture.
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
