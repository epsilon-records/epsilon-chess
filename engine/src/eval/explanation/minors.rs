//! Static exchange preferences, never a search score or a forced trade.
use super::*;

pub(super) fn guidance(b: &Board, c: usize) -> Option<String> {
    let us = |kind: usize| b.pieces[6 * c + kind];
    let them = |kind: usize| b.pieces[6 * (1 - c) + kind];
    let side = COLOR_NAMES[c];
    let king = b.king_square(1 - c);
    let ring = attacks::KING_ATTACKS[king] | bit(king);
    let pair = |bb| {
        squares(bb)
            .map(square_name)
            .collect::<Vec<_>>()
            .join(" and ")
    };
    let bishops = us(BISHOP);
    let knights = us(KNIGHT);

    // A pinned piece cannot freely use its apparent range. Avoid a trade
    // recommendation while in check or when a minor shields our king.
    let own_king = b.king_square(c);
    let exposed = |sq| {
        let occ = b.occupied() & !bit(sq);
        attacks::rook(own_king, occ) & (them(ROOK) | them(QUEEN)) != 0
            || attacks::bishop(own_king, occ) & (them(BISHOP) | them(QUEEN)) != 0
    };
    if b.is_attacked(own_king, 1 - c) || squares(knights | bishops).any(exposed) {
        return None;
    }

    // Two knights on the board alone are not evidence of cooperation.
    if knights.count_ones() == 2 && b.occupied().count_ones() > 4 {
        let mut attacks = squares(knights).map(|sq| b.attacked_from(sq));
        let first = attacks.next()?;
        let second = attacks.next()?;
        let targets = first & second & b.by_color[1 - c] & !them(KING);
        let pressure = if let Some(target) = squares(targets).next() {
            format!(
                "both attack the {} on {}",
                PIECE_NAMES[b.piece_at(target)?.1],
                square_name(target)
            )
        } else if first & ring != 0 && second & ring != 0 {
            format!("both attack squares near the king on {}", square_name(king))
        } else {
            String::new()
        };
        if !pressure.is_empty() {
            return Some(format!(
                "{side} should try to keep the knights on {} together. They {pressure}.",
                pair(knights)
            ));
        }
    }

    let available = !b.by_color[c] & !pawn_attacks(1 - c, them(PAWN));
    let reach = |sq| (b.attacked_from(sq) & available).count_ones() as i32;
    if bishops.count_ones() == 2
        && bishops & LIGHT != 0
        && bishops & !LIGHT != 0
        && squares(bishops).all(|sq| reach(sq) >= TYPICAL_MOBILITY[BISHOP])
    {
        return Some(format!("{side} should favor keeping the bishop pair on {}. Both have open diagonals and together they cover both colors.", pair(bishops)));
    }

    let opposite = bishops.count_ones() == 1
        && them(BISHOP).count_ones() == 1
        && (bishops & LIGHT != 0) != (them(BISHOP) & LIGHT != 0);
    let color = if bishops & LIGHT != 0 {
        "light"
    } else {
        "dark"
    };
    if opposite
        && (KNIGHT..=QUEEN)
            .filter(|&k| k != BISHOP)
            .all(|k| us(k) | them(k) == 0)
    {
        return Some(format!("Opposite-colored bishops often make it harder to convert a lead. {side} can aim to blockade pawns on {color} squares where the other bishop cannot intervene."));
    }
    let bishop = squares(bishops).max_by_key(|&sq| reach(sq));
    let knight = squares(knights).max_by_key(|&sq| reach(sq));
    if opposite {
        let sq = bishop?;
        if b.attacked_from(sq) & ring & !b.by_color[c] != 0 {
            return Some(format!("{side} should favor keeping the bishop on {}. With opposite-colored bishops, its rival cannot contest the {color} squares near the king on {}.", square_name(sq), square_name(king)));
        }
    }

    // Compare each piece with its own mobility norm, not raw range alone.
    // Avoid picking a winner for a small difference or two undeveloped pieces.
    if !opposite
        && bishops.count_ones() == 1
        && knights == 0
        && them(KNIGHT) != 0
        && reach(bishop?) >= TYPICAL_MOBILITY[BISHOP]
    {
        return Some(format!("{side} should consider keeping the bishop on {} against the knight. Its open diagonals let it work at long range.", square_name(bishop?)));
    }
    if knights.count_ones() == 1
        && bishops == 0
        && them(BISHOP) != 0
        && pawn_attacks(c, us(PAWN)) & knights != 0
        && pawn_attacks(1 - c, them(PAWN)) & knights == 0
        && reach(knight?) >= TYPICAL_MOBILITY[KNIGHT]
    {
        return Some(format!("{side} should consider keeping the knight on {} against the bishop. A pawn supports it and no enemy pawn currently attacks it.", square_name(knight?)));
    }
    let mut advice = None;
    if let (Some(bs), Some(ns)) = (bishop, knight) {
        let bm = reach(bs);
        let nm = reach(ns);
        let gap = (bm - TYPICAL_MOBILITY[BISHOP]) - (nm - TYPICAL_MOBILITY[KNIGHT]);
        let (bs, ns) = (square_name(bs), square_name(ns));
        if bm >= TYPICAL_MOBILITY[BISHOP] && gap >= 2 {
            advice = Some(format!("{side} should favor keeping the bishop on {bs} over the knight on {ns}. Its diagonals cover {bm} squares versus {nm} for the knight, excluding friendly pieces and enemy pawn attacks."));
        } else if nm >= TYPICAL_MOBILITY[KNIGHT] && gap <= -2 && nm > bm {
            advice = Some(format!("{side} should favor keeping the knight on {ns} over the bishop on {bs}. It covers {nm} squares versus {bm} for the bishop, excluding friendly pieces and enemy pawn attacks."));
        }
    }
    if opposite {
        let note = "With opposite-colored bishops, each side can attack squares the other bishop cannot defend.";
        return Some(advice.map_or_else(|| note.to_string(), |s| format!("{s} {note}")));
    }
    advice
}

#[cfg(test)]
mod tests {
    use super::*;

    fn plan(fen: &str, c: usize) -> String {
        read(&Board::from_fen(fen).unwrap()).minor_plans[c]
            .clone()
            .unwrap_or_default()
    }

    #[test]
    fn compares_reach_from_either_side_without_a_blanket_preference() {
        assert!(plan(crate::START_FEN, WHITE).is_empty());
        assert!(plan("6k1/8/8/8/3B4/8/8/1N2K3 w - - 0 1", WHITE)
            .contains("bishop on d4 over the knight on b1"));
        assert!(plan("2b1k3/1p1p4/8/4n3/8/8/8/4K3 w - - 0 1", BLACK)
            .contains("knight on e5 over the bishop on c8"));
        assert!(plan("4r1k1/8/8/4N3/8/8/1P1P4/2B1K3 w - - 0 1", WHITE).is_empty());
    }

    #[test]
    fn coordinated_knights_require_a_shared_target_or_king_attack() {
        let pair = "6k1/p7/8/4N1N1/8/8/8/4K3 w - - 0 1";
        assert!(plan(pair, WHITE).contains("knights on e5 and g5"));
        assert!(plan(pair, BLACK).is_empty());
        assert!(plan("k7/5r2/8/4N1N1/8/8/8/4K3 b - - 0 1", WHITE)
            .contains("both attack the rook on f7"));
        assert!(plan("6k1/p7/8/8/8/8/8/1N2K1N1 w - - 0 1", WHITE).is_empty());
    }

    #[test]
    fn opposite_bishops_distinguish_attacks_from_drawish_endings() {
        let ending = "2b3k1/p7/8/8/8/8/P7/2B1K3 w - - 0 1";
        assert!(plan(ending, WHITE).contains("harder to convert"));
        assert!(plan(ending, WHITE).contains("dark squares"));
        assert!(plan(ending, BLACK).contains("light squares"));
        assert!(plan(&ending.replace("2b3k1", "3b2k1"), WHITE).is_empty());
        let quiet = "2b3k1/p7/8/8/8/8/P7/2B1K2R w - - 0 1";
        assert!(!plan(quiet, WHITE).contains("cannot contest"));
        let attack = "2b5/p5k1/8/8/8/8/P7/2B1K2R w - - 0 1";
        assert!(plan(attack, WHITE).contains("cannot contest"));
        assert!(!plan(attack, BLACK).contains("harder to convert"));
    }

    #[test]
    fn active_pair_and_supported_knight() {
        assert!(plan("1n4k1/8/8/8/3B4/8/8/4K3 w - - 0 1", WHITE).contains("open diagonals"));
        assert!(plan("6k1/8/8/8/3BB3/8/8/4K3 w - - 0 1", WHITE).contains("bishop pair"));
        assert!(plan("2b3k1/8/8/4N3/3P4/8/8/4K3 w - - 0 1", WHITE).contains("pawn supports"));
    }
}
