//! Square control: which pieces attack and defend each square, which are pinned, and which
//! legal moves reach it.

use epsilon_engine::{types::*, Board};

/// Square index from a name such as "e4".
fn sq(name: &str) -> usize {
    parse_square(name).unwrap()
}

/// The knight on e2 is pinned to the king on e1 by the rook on e8.
const PIN: &str = "k3r3/8/8/2p5/8/2P5/4N3/4K3 w - - 0 1";

/// A pinned piece still controls squares, but has no legal move to them.
#[test]
fn pinned_knight_and_pawn_contest_an_empty_square() {
    let report = Board::from_fen(PIN).unwrap().square_control();
    let d4 = sq("d4");
    let white = &report.sides[WHITE];
    assert_eq!(white.pinned, bit(sq("e2")));
    assert_eq!(white.defenses[sq("e2")], 1);
    assert_ne!(report.contested & bit(sq("e2")), 0);
    assert_eq!(white.attackers[d4], bit(sq("e2")) | bit(sq("c3")));
    assert_eq!(white.attacks[d4], 2);
    assert_eq!(white.defenses[d4], 0);
    assert_eq!(report.sides[BLACK].attacks[d4], 1);
    assert_ne!(report.contested & bit(d4), 0);
    assert_eq!(report.legal_sources[d4], 0);
    assert_eq!(white.attacks[sq("c4")], 0);
    assert_eq!(report.legal_sources[sq("c4")], bit(sq("c3")));
}

/// Rays stop at the first piece. If it is a friendly piece, it counts as defended.
#[test]
fn friendly_blocker_is_defended_and_stops_the_ray() {
    let report = Board::from_fen("7k/8/8/8/P7/8/8/R6K w - - 0 1")
        .unwrap()
        .square_control();
    let white = &report.sides[WHITE];
    assert_eq!(white.defenses[sq("a4")], 1);
    assert_eq!(white.attacks[sq("a5")], 0);
    assert_eq!(white.attacks[sq("b5")], 1);
    assert_eq!(report.legal_sources[sq("a4")], 0);
}

/// A pinned bishop may move along the pinning line, up to capturing the attacker.
#[test]
fn diagonal_pin_allows_moves_along_the_ray() {
    let report = Board::from_fen("7k/8/8/4b3/8/8/1B6/K7 w - - 0 1")
        .unwrap()
        .square_control();
    let bishop = bit(sq("b2"));
    assert_eq!(report.sides[WHITE].pinned, bishop);
    assert_eq!(report.legal_sources[sq("e5")], bishop);
    assert_eq!(report.legal_sources[sq("c1")], 0);
}

/// The report is repeatable, mirrors with the colors swapped, and agrees with a slow
/// recomputation from each piece's attacks.
#[test]
fn repeated_and_color_swapped_maps_match_forward_attacks() {
    for board in [Board::start(), Board::from_fen(PIN).unwrap()] {
        let a = board.square_control();
        assert_eq!(a, board.square_control());
        let b = board.flipped().square_control();
        assert_eq!(a.side_to_move, 1 - b.side_to_move);
        assert_eq!(a.contested.swap_bytes(), b.contested);
        for color in [WHITE, BLACK] {
            let x = &a.sides[color];
            let y = &b.sides[1 - color];
            assert_eq!(x.pinned.swap_bytes(), y.pinned);
            let mut covered = 0;
            for s in 0..64 {
                // XOR with 56 flips the rank. `swap_bytes` does the same to a whole bitboard.
                let t = s ^ 56;
                let mut sources = 0;
                for from in 0..64 {
                    if board.by_color[color] & bit(from) != 0
                        && board.attacked_from(from) & bit(s) != 0
                    {
                        sources |= bit(from);
                        covered |= bit(s);
                    }
                }
                assert_eq!(x.attackers[s], sources);
                assert_eq!(x.attacks[s], sources.count_ones());
                assert_eq!(x.attackers[s].swap_bytes(), y.attackers[t]);
                assert_eq!(x.attacks[s], y.attacks[t]);
                assert_eq!(x.defenses[s], y.defenses[t]);
                assert_eq!(a.legal_sources[s].swap_bytes(), b.legal_sources[t]);
            }
            assert_eq!(x.covered, covered);
            assert_eq!(x.covered.swap_bytes(), y.covered);
        }
    }
}

/// The report ignores the move counters and leaves the board unchanged, even at their maximum.
fn check_counter_snapshot(side: &str, counters: &str) {
    let position = format!("7k/8/8/8/8/8/8/K7 {side} - -");
    let fen = format!("{position} {counters}");
    let board = Board::from_fen(&fen).unwrap();
    let baseline = Board::from_fen(&format!("{position} 0 1")).unwrap();
    assert_eq!(board.square_control(), baseline.square_control());
    assert_eq!(board.to_fen(), fen);
}

#[test]
fn max_fullmove_with_black_to_move() {
    check_counter_snapshot("b", "0 65535");
}

#[test]
fn max_halfmove_with_quiet_move() {
    check_counter_snapshot("w", "65535 1");
}

/// Four promotion choices count as one origin square.
#[test]
fn promotions_share_one_legal_origin() {
    let mut board = Board::from_fen("7k/P7/8/8/8/8/8/7K w - - 0 1").unwrap();
    assert_eq!(
        board
            .legal_moves()
            .iter()
            .filter(|m| m.to() == sq("a8"))
            .count(),
        4
    );
    assert_eq!(
        board.square_control().legal_sources[sq("a8")],
        bit(sq("a7"))
    );
}

/// With two pieces between king and rook, neither is pinned.
#[test]
fn second_blocker_prevents_absolute_pin() {
    let board = Board::from_fen("k3r3/8/8/4p3/8/2P5/4N3/4K3 w - - 0 1").unwrap();
    let report = board.square_control();
    assert_eq!(report.sides[WHITE].pinned, 0);
    assert_eq!(report.legal_sources[sq("d4")], bit(sq("e2")));
}
