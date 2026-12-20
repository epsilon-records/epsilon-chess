//! Display-only reading of the current board, independent of the last decision.
mod minors;
use super::*;
use crate::rules::{COLOR_NAMES, PIECE_NAMES};

#[derive(Clone, Copy)]
enum Factor {
    Placement,
    Mobility,
    Pawns,
    Pieces,
    King,
}

pub(crate) struct Reading {
    pub position: i32,
    pub material: i32,
    pub strengths: [Option<String>; 2],
    pub minor_plans: [Option<String>; 2],
    pub targets: [Option<String>; 2],
}

impl Reading {
    pub fn summary(&self) -> String {
        let Self {
            position,
            material,
            strengths,
            ..
        } = self;
        let edge = if *position == 0 {
            "Neither side has a clear positional edge.".to_owned()
        } else {
            let c = if *position > 0 { WHITE } else { BLACK };
            format!(
                "{} has the positional edge thanks to {}.",
                COLOR_NAMES[c],
                strengths[c].as_ref().unwrap()
            )
        };
        format!("{edge}\nPosition {position:+} cp · Material {material:+} cp")
    }
}

#[cfg(test)]
fn explain(b: &Board) -> String {
    read(b).summary()
}

/// Compare the static buckets before draw scaling and tempo. Keep the common
/// denominator until after summing so small opposing terms can cancel.
pub(crate) fn read(b: &Board) -> Reading {
    let d = breakdown(b);
    let weight = |s: Score| s.0 * d.phase + s.1 * (MAX_PHASE - d.phase);
    let difference = |v: [Score; 2]| weight(v[WHITE]) - weight(v[BLACK]);
    let factors = [
        (Factor::Placement, difference(d.position)),
        (Factor::Mobility, difference(d.mobility)),
        (Factor::Pawns, difference(d.pawns)),
        (Factor::Pieces, difference(d.pieces)),
        (Factor::King, difference(d.king)),
    ];
    let material = difference(d.material) / MAX_PHASE;
    let position = factors.iter().map(|(_, v)| v).sum::<i32>() / MAX_PHASE;
    let strengths = [WHITE, BLACK].map(|c| {
        let sign = if c == WHITE { 1 } else { -1 };
        factors
            .into_iter()
            .filter(|(_, v)| v * sign > 0)
            .max_by_key(|(_, v)| v * sign)
            .map(|(factor, _)| evidence(b, c, factor, weight))
    });
    // Geometric attacks only. A defended or pinned target need not be lost.
    let targets = [WHITE, BLACK].map(|c| {
        squares(b.by_color[c])
            .filter(|&sq| b.attackers_bb(sq, 1 - c) != 0)
            .max_by_key(|&sq| b.piece_at(sq).unwrap().1)
            .map(|sq| {
                format!(
                    "{} on {}",
                    PIECE_NAMES[b.piece_at(sq).unwrap().1],
                    square_name(sq)
                )
            })
    });
    Reading {
        position,
        material,
        strengths,
        minor_plans: [WHITE, BLACK].map(|c| minors::guidance(b, c)),
        targets,
    }
}

fn squares(bb: Bitboard) -> impl Iterator<Item = usize> {
    crate::rules::squares(bb).into_iter()
}

fn evidence(b: &Board, c: usize, factor: Factor, weight: impl Fn(Score) -> i32) -> String {
    let them = 1 - c;
    let pieces = |side: usize, kind: usize| b.pieces[6 * side + kind];
    let list = |bb| squares(bb).map(square_name).collect::<Vec<_>>().join(", ");
    let ours = pieces(c, PAWN);
    let theirs = pieces(them, PAWN);
    match factor {
        Factor::King => {
            let king = b.king_square(them);
            let attackers = squares(attacks::KING_ATTACKS[king] | bit(king))
                .fold(0, |all, sq| all | b.attackers_bb(sq, c))
                & !(ours | pieces(c, KING));
            if attackers.count_ones() >= 2 && pieces(c, QUEEN) != 0 {
                format!(
                    "king safety (pieces on {} attack the area around {}’s king on {})",
                    list(attackers),
                    COLOR_NAMES[them],
                    square_name(king)
                )
            } else {
                format!(
                    "better pawn shelter for the king on {} compared with {}’s king on {}",
                    square_name(b.king_square(c)),
                    COLOR_NAMES[them],
                    square_name(king)
                )
            }
        }
        Factor::Pawns => {
            if let Some(sq) = squares(ours)
                .find(|&sq| passed_span(c, sq) & (theirs | (ours & file_mask(sq & 7))) == 0)
            {
                format!(
                    "stronger pawn structure, including a passed pawn on {}",
                    square_name(sq)
                )
            } else if let Some(sq) =
                squares(theirs).find(|&sq| adjacent_files(sq & 7) & theirs == 0)
            {
                format!(
                    "pawn structure ({} has an isolated pawn on {})",
                    COLOR_NAMES[them],
                    square_name(sq)
                )
            } else {
                let side = if ours != 0 { c } else { them };
                format!(
                    "pawn structure ({} pawns on {})",
                    COLOR_NAMES[side],
                    list(pieces(side, PAWN))
                )
            }
        }
        Factor::Pieces => {
            if pieces(c, BISHOP).count_ones() >= 2 && pieces(them, BISHOP).count_ones() < 2 {
                return format!("the bishop pair on {}", list(pieces(c, BISHOP)));
            }
            let rooks = pieces(c, ROOK);
            if let Some(sq) = squares(rooks).find(|&sq| ours & file_mask(sq & 7) == 0) {
                let file = if theirs & file_mask(sq & 7) == 0 {
                    "an open"
                } else {
                    "a semi-open"
                };
                return format!(
                    "rook activity (the rook on {} sits on {file} file)",
                    square_name(sq)
                );
            }
            format!("rook activity on {}", list(rooks))
        }
        Factor::Placement | Factor::Mobility => {
            let mobility = matches!(factor, Factor::Mobility);
            let label = if mobility {
                "piece mobility"
            } else {
                "piece placement"
            };
            // Pick an illustrative piece from either side. A trapped enemy
            // piece can explain the advantage even if we have no such piece.
            let mut best: Option<(i32, usize, usize, usize, i32)> = None;
            for side in [c, them] {
                let available = !b.by_color[side] & !pawn_attacks(1 - side, pieces(1 - side, PAWN));
                for kind in if mobility {
                    KNIGHT..=QUEEN
                } else {
                    PAWN..=KING
                } {
                    for sq in squares(pieces(side, kind)) {
                        let count = (b.attacked_from(sq) & available).count_ones() as i32;
                        // Ignore mirror pairs that cancel. Use square counts
                        // only to illustrate mobility, never to rescore it.
                        let mirror = sq ^ 56;
                        if pieces(1 - side, kind) & bit(mirror) != 0 {
                            let other =
                                !b.by_color[1 - side] & !pawn_attacks(side, pieces(side, PAWN));
                            if !mobility
                                || (b.attacked_from(mirror) & other).count_ones() as i32 == count
                            {
                                continue;
                            }
                        }
                        let example = if mobility {
                            count - TYPICAL_MOBILITY[kind]
                        } else {
                            weight(pst()[kind][relative(side, sq)])
                        };
                        let impact = example * if side == c { 1 } else { -1 };
                        if best.is_none_or(|(prev, ..)| impact > prev) {
                            best = Some((impact, side, kind, sq, count));
                        }
                    }
                }
            }
            let Some((_, side, kind, sq, count)) = best else {
                return label.into();
            };
            let piece = format!(
                "{}’s {} on {}",
                COLOR_NAMES[side],
                PIECE_NAMES[kind],
                square_name(sq)
            );
            if mobility {
                let noun = if count == 1 { "square" } else { "squares" };
                format!("{label} ({piece} attacks {count} {noun} after excluding friendly pieces and enemy pawn attacks)")
            } else {
                let unmatched = |color| pieces(color, kind) & !pieces(1 - color, kind).swap_bytes();
                let value = |color, at| weight(pst()[kind][relative(color, at)]);
                let best = squares(unmatched(c)).max_by_key(|&at| value(c, at));
                let worst = squares(unmatched(them)).min_by_key(|&at| value(them, at));
                if let (Some(a), Some(b)) = (best, worst) {
                    if value(c, a) > value(them, b) {
                        return format!(
                            "{label} (the {} on {} is better placed than the one on {})",
                            PIECE_NAMES[kind],
                            square_name(a),
                            square_name(b)
                        );
                    }
                }
                let effect = if side == c { "helps" } else { "hurts" };
                format!("{label} ({piece} {effect} {})", COLOR_NAMES[side])
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{Game, START_FEN};

    #[test]
    fn follows_the_current_board() {
        let mut game = Game::new(START_FEN).unwrap();
        let start = explain(game.current());
        assert!(start.contains("Neither side"));
        assert!(start.contains("Position +0 cp · Material +0 cp"));
        assert!(game.play_uci("g1f3"));
        let next = explain(game.current());
        assert!(next.starts_with("White has the positional edge"));
        assert!(next.contains("knight on f3"));
        assert!(next.contains("Material +0 cp"));
        game.undo();
        assert_eq!(explain(game.current()), start);
    }

    #[test]
    fn mixed_phase_truncates_material_and_position_independently() {
        let board = Board::from_fen("4k3/6pp/2P5/8/8/8/8/R3K3 w - - 0 1").unwrap();
        let d = breakdown(&board);
        assert_eq!(d.phase, 2);
        // Material (390, 415) and position (83, 102) each lose a
        // fraction of a cp. Tapering their sum keeps one more cp.
        assert_eq!(d.total, 513);
        assert!(explain(&board).ends_with("Position +100 cp · Material +412 cp"));
    }

    #[test]
    fn passed_pawn_edge_reverses_with_colors_but_not_turn() {
        let read = |fen| explain(&Board::from_fen(fen).unwrap());
        let white = read("4k3/6pp/2P5/8/8/8/8/4K3 w - - 0 1");
        let black = read("4k3/8/8/8/8/2p5/6PP/4K3 b - - 0 1");
        assert_eq!(white, read("4k3/6pp/2P5/8/8/8/8/4K3 b - - 0 1"));
        assert!(white.starts_with("White has the positional edge"));
        assert!(white.contains("passed pawn on c6"));
        assert!(black.contains("passed pawn on c3"));
        assert!(black.starts_with("Black has the positional edge"));
        assert!(white.ends_with("Position +72 cp · Material -115 cp"));
        assert!(black.ends_with("Position -72 cp · Material +115 cp"));
    }
}
