//! Deterministic classical evaluation breakdown, invariant and mirror symmetry tests.
//!
//! Scores come in pairs: middlegame first, endgame second. Per-side arrays hold White at index
//! 0 and Black at 1.

use epsilon_engine::eval::{
    breakdown, detailed_breakdown, evaluate, DetailedBreakdown, MAX_PHASE, TEMPO,
};
use epsilon_engine::types::{BLACK, WHITE};
use epsilon_engine::{Board, START_FEN};

/// Named positions that together exercise every evaluation term.
const REPRESENTATIVE_FENS: &[(&str, &str)] = &[
    ("startpos", START_FEN),
    (
        "after_1_e4",
        "rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq e3 0 1",
    ),
    (
        "kiwipete",
        "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1",
    ),
    (
        "open_italian",
        "r1bqkbnr/pppp1ppp/2n5/4p3/2B1P3/5N2/PPPP1PPP/RNBQK2R b KQkq - 3 3",
    ),
    (
        "king_attack_middlegame",
        "r2q1rk1/pp2bppp/2n1pn2/3p4/3P4/2NBPN2/PPQ2PPP/R3K2R w KQ - 0 10",
    ),
    (
        "queen_plus_pieces_attack",
        "4rrk1/pp3ppp/2p5/8/4Q3/2N2B2/PPP2PPP/4R1K1 w - - 0 1",
    ),
    (
        "pawn_structure_doubled_iso_passed",
        "4k3/p2p4/8/3P1P2/2P5/4P3/P3P2P/4K3 w - - 0 1",
    ),
    (
        "rook_open_semi_seventh",
        "4k3/1p2pppp/8/8/8/8/1P3PPP/3RR1K1 w - - 0 1",
    ),
    ("rook_seventh_rank", "6k1/1R3p1p/8/8/8/8/5PPP/6K1 w - - 0 1"),
    (
        "bishop_pair_vs_knights",
        "4k3/pp3ppp/8/8/2B1B3/8/PP3PPP/4K3 w - - 0 1",
    ),
    (
        "opposite_color_bishops",
        "4k3/pp3ppp/8/8/2B5/8/PP3PPP/2b1K3 w - - 0 1",
    ),
    ("pawnless_minor_drawish", "4k3/8/8/8/8/2N5/8/4K3 w - - 0 1"),
    (
        "pawnless_rook_vs_minor",
        "4k3/8/8/8/8/2R5/8/2b1K3 w - - 0 1",
    ),
    (
        "black_to_move_imbalanced",
        "r1b2rk1/2q1bppp/p2p1n2/np2p3/3PP3/2P2N1P/PPB2PP1/RNBQR1K1 b - - 0 12",
    ),
];

/// Checks that swapping colors swaps every per-side term and negates every total from White's
/// point of view.
fn assert_flipped_terms_match(orig: &DetailedBreakdown, flipped: &DetailedBreakdown) {
    assert_eq!(
        flipped.summary.material,
        [orig.summary.material[1], orig.summary.material[0]]
    );
    assert_eq!(
        flipped.summary.position,
        [orig.summary.position[1], orig.summary.position[0]]
    );
    assert_eq!(
        flipped.summary.mobility,
        [orig.summary.mobility[1], orig.summary.mobility[0]]
    );
    assert_eq!(
        flipped.summary.pawns,
        [orig.summary.pawns[1], orig.summary.pawns[0]]
    );
    assert_eq!(
        flipped.summary.pieces,
        [orig.summary.pieces[1], orig.summary.pieces[0]]
    );
    assert_eq!(
        flipped.summary.king,
        [orig.summary.king[1], orig.summary.king[0]]
    );
    assert_eq!(flipped.summary.phase, orig.summary.phase);
    assert_eq!(flipped.summary.total, -orig.summary.total);

    assert_eq!(
        flipped.material_by_piece,
        [orig.material_by_piece[1], orig.material_by_piece[0]]
    );
    assert_eq!(
        flipped.position_by_piece,
        [orig.position_by_piece[1], orig.position_by_piece[0]]
    );
    assert_eq!(
        flipped.mobility_by_piece,
        [orig.mobility_by_piece[1], orig.mobility_by_piece[0]]
    );
    assert_eq!(
        flipped.doubled_pawns,
        [orig.doubled_pawns[1], orig.doubled_pawns[0]]
    );
    assert_eq!(
        flipped.isolated_pawns,
        [orig.isolated_pawns[1], orig.isolated_pawns[0]]
    );
    assert_eq!(
        flipped.passed_pawns,
        [orig.passed_pawns[1], orig.passed_pawns[0]]
    );
    assert_eq!(
        flipped.connected_pawns,
        [orig.connected_pawns[1], orig.connected_pawns[0]]
    );
    assert_eq!(
        flipped.bishop_pair,
        [orig.bishop_pair[1], orig.bishop_pair[0]]
    );
    assert_eq!(
        flipped.rook_open_file,
        [orig.rook_open_file[1], orig.rook_open_file[0]]
    );
    assert_eq!(
        flipped.rook_semi_open_file,
        [orig.rook_semi_open_file[1], orig.rook_semi_open_file[0]]
    );
    assert_eq!(
        flipped.rook_seventh,
        [orig.rook_seventh[1], orig.rook_seventh[0]]
    );
    assert_eq!(
        flipped.king_shelter,
        [orig.king_shelter[1], orig.king_shelter[0]]
    );
    assert_eq!(
        flipped.king_attacks,
        [orig.king_attacks[1], orig.king_attacks[0]]
    );

    assert_eq!(flipped.mg, -orig.mg);
    assert_eq!(flipped.eg, -orig.eg);
    // The scale depends on which side is ahead, so it is only comparable if one is.
    if orig.eg != 0 {
        assert_eq!(flipped.summary.scale, orig.summary.scale);
    }
    assert_eq!(flipped.scaled_eg, -orig.scaled_eg);
    assert_eq!(flipped.tempo, -orig.tempo);
    assert_eq!(flipped.side_to_move_total, orig.side_to_move_total);
}

/// Every breakdown adds up, repeats exactly, matches the fast evaluation and is symmetric.
#[test]
fn representative_positions_invariants_determinism_and_symmetry() {
    for &(name, fen) in REPRESENTATIVE_FENS {
        let board =
            Board::from_fen(fen).unwrap_or_else(|e| panic!("invalid FEN for {name}: {e:?}"));
        let summary = breakdown(&board);
        let detailed_a = detailed_breakdown(&board);
        let detailed_b = detailed_breakdown(&board);

        assert_eq!(
            detailed_a, detailed_b,
            "{name}: breakdown must be deterministic"
        );
        assert_eq!(
            detailed_a.to_json(&board),
            detailed_b.to_json(&board),
            "{name}: JSON must be deterministic"
        );
        assert_eq!(
            detailed_a.summary, summary,
            "{name}: detailed.summary must match breakdown()"
        );
        assert_eq!(
            detailed_a.side_to_move_total,
            evaluate(&board),
            "{name}: side_to_move_total must match evaluate()"
        );
        detailed_a
            .check_invariants(board.side)
            .unwrap_or_else(|err| panic!("{name}: {err}"));

        let flipped_board = board.flipped();
        let flipped = detailed_breakdown(&flipped_board);
        flipped
            .check_invariants(flipped_board.side)
            .unwrap_or_else(|err| panic!("{name} (flipped): {err}"));
        assert_flipped_terms_match(&detailed_a, &flipped);
        assert_eq!(
            evaluate(&board),
            evaluate(&flipped_board),
            "{name}: side-to-move score must be symmetric"
        );
    }
}

/// The starting position is level apart from the bonus for the side to move.
#[test]
fn startpos_and_tempo_convention() {
    let start = Board::from_fen(START_FEN).unwrap();
    let d = detailed_breakdown(&start);
    assert_eq!(d.summary.phase, MAX_PHASE);
    assert_eq!(d.summary.scale, 64);
    assert_eq!(d.mg, 0);
    assert_eq!(d.eg, 0);
    assert_eq!(d.summary.total, 0);
    assert_eq!(d.tempo, TEMPO);
    assert_eq!(d.side_to_move_total, TEMPO);
    assert_eq!(evaluate(&start), TEMPO);

    // Flipping startpos puts Black to move on a symmetric board: whiteTotal stays 0,
    // tempo in White POV flips sign, and side-to-move static eval stays +TEMPO.
    let flipped = start.flipped();
    assert_eq!(flipped.side, BLACK);
    let df = detailed_breakdown(&flipped);
    assert_eq!(df.summary.total, 0);
    assert_eq!(df.tempo, -TEMPO);
    assert_eq!(df.side_to_move_total, TEMPO);
    assert_eq!(evaluate(&flipped), TEMPO);
}

/// Each term has the expected sign in a position made for it.
#[test]
fn individual_evaluation_terms_activate_as_expected() {
    // Doubled, isolated, passed, and connected pawns.
    let pawns = detailed_breakdown(
        &Board::from_fen("4k3/p2p4/8/3P1P2/2P5/4P3/P3P2P/4K3 w - - 0 1").unwrap(),
    );
    assert!(pawns.doubled_pawns[WHITE].0 < 0 && pawns.doubled_pawns[WHITE].1 < 0);
    assert!(pawns.isolated_pawns[WHITE].0 < 0 && pawns.isolated_pawns[WHITE].1 < 0);
    assert!(pawns.passed_pawns[WHITE].0 > 0 && pawns.passed_pawns[WHITE].1 > 0);
    assert!(pawns.connected_pawns[WHITE].0 > 0 && pawns.connected_pawns[WHITE].1 > 0);

    // Rooks on open, semi-open, and seventh rank.
    let rooks = detailed_breakdown(
        &Board::from_fen("4k3/1p2pppp/8/8/8/8/1P3PPP/3RR1K1 w - - 0 1").unwrap(),
    );
    assert!(rooks.rook_open_file[WHITE].0 > 0);
    assert!(rooks.rook_semi_open_file[WHITE].0 > 0);
    let seventh =
        detailed_breakdown(&Board::from_fen("6k1/1R3p1p/8/8/8/8/5PPP/6K1 w - - 0 1").unwrap());
    assert!(seventh.rook_seventh[WHITE].0 > 0 && seventh.rook_seventh[WHITE].1 > 0);

    // Bishop pair.
    let bp = detailed_breakdown(
        &Board::from_fen("4k3/pp3ppp/8/8/2B1B3/8/PP3PPP/4K3 w - - 0 1").unwrap(),
    );
    assert_eq!(bp.bishop_pair[WHITE].0, 30);
    assert_eq!(bp.bishop_pair[WHITE].1, 55);
    assert_eq!(bp.bishop_pair[BLACK].0, 0);

    // King shelter and king zone attacks (queen + bishop + rook targeting g8 zone).
    let attack = detailed_breakdown(
        &Board::from_fen("4rrk1/pp3ppp/2p5/8/4Q3/2N2B2/PPP2PPP/4R1K1 w - - 0 1").unwrap(),
    );
    assert!(attack.king_shelter[WHITE].0 > 0);
    assert!(attack.king_shelter[BLACK].0 > 0);
    let heavy_attack =
        detailed_breakdown(&Board::from_fen("5rk1/5ppp/8/7Q/8/3B4/8/5RK1 w - - 0 1").unwrap());
    assert!(
        heavy_attack.king_attacks[BLACK].0 < 0,
        "expected king attack penalty on Black: {:?}",
        heavy_attack.king_attacks
    );

    // Endgame scaling factors.
    let ocb = detailed_breakdown(
        &Board::from_fen("4k3/pp3ppp/8/8/2B5/8/PP3PPP/2b1K3 w - - 0 1").unwrap(),
    );
    assert_eq!(ocb.summary.scale, 32);
    let minor = detailed_breakdown(&Board::from_fen("4k3/8/8/8/8/2N5/8/4K3 w - - 0 1").unwrap());
    assert_eq!(minor.summary.scale, 0);
    let rook_vs_bishop =
        detailed_breakdown(&Board::from_fen("4k3/8/8/8/8/2R5/8/2b1K3 w - - 0 1").unwrap());
    assert_eq!(rook_vs_bishop.summary.scale, 16);
}

/// The breakdown agrees with the fast evaluation, and the side to move only changes the tempo
/// bonus.
#[test]
fn preserves_static_evaluation_scores() {
    // Regression guard: ensure detailed breakdown refactor preserves exact evaluate() scores.
    let kiwipete =
        Board::from_fen("r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1")
            .unwrap();
    let e_kiwipete = evaluate(&kiwipete);
    let d_kiwipete = detailed_breakdown(&kiwipete);
    assert_eq!(d_kiwipete.side_to_move_total, e_kiwipete);

    // Pure material-advantage sanity check with side-to-move sign convention.
    let white_up_queen = Board::from_fen("4k3/8/8/8/8/8/8/3QK3 w - - 0 1").unwrap();
    let black_to_move_down_queen = Board::from_fen("4k3/8/8/8/8/8/8/3QK3 b - - 0 1").unwrap();
    let w_eval = evaluate(&white_up_queen);
    let b_eval = evaluate(&black_to_move_down_queen);
    assert!(
        w_eval > 800,
        "White up a queen should score > 800 cp, got {w_eval}"
    );
    assert_eq!(w_eval + b_eval, 2 * TEMPO, "flipping side to move without moving pieces keeps whiteTotal constant and adds TEMPO to each side to move");
}

/// With doubled passed pawns in a knight against bishop ending, the king's escort counts for
/// more.
#[test]
fn knight_against_bishop_values_king_support_on_a_single_file() {
    let board = Board::from_fen("8/8/2n2k2/5p2/5p2/8/2B2K2/8 w - - 0 1").unwrap();
    let supported = Board::from_fen("8/8/2n5/5p2/5pk1/8/2B2K2/8 w - - 0 1").unwrap();
    let d = detailed_breakdown(&board);
    assert_eq!(d.summary.scale, 64);
    assert_flipped_terms_match(&d, &detailed_breakdown(&board.flipped()));
    let passer = |b: &Board| detailed_breakdown(b).passed_pawns[BLACK].1;
    assert!(passer(&supported) > passer(&board));

    // Same front square, but outside the knight vs bishop material class.
    // The defender is two steps closer, so the extra term costs 40 cp.
    for fen in [
        "8/8/2b2k2/5p2/5p2/8/2B2K2/8 w - - 0 1",
        "8/8/2n2k2/5p2/5p2/8/2N2K2/8 w - - 0 1",
        "8/8/2n2k2/5p2/5p2/8/P1B2K2/8 w - - 0 1",
        "8/8/2n2k2/5p2/5p2/8/2B2K2/r7 w - - 0 1",
    ] {
        assert_eq!(
            passer(&Board::from_fen(fen).unwrap()),
            passer(&board) + 40,
            "{fen}"
        );
    }
}

/// A knight that attacks the blockading bishop gains a move for the passed pawn.
#[test]
fn attacking_the_defending_bishop_gains_one_tempo_for_the_passer() {
    // Same kings and pawns. The bishop escapes the knight's attack with Bb1.
    let attacked = Board::from_fen("8/8/5k2/5p2/1n3p2/8/2B5/7K w - - 1 2").unwrap();
    let escaped = Board::from_fen("8/8/5k2/5p2/1n3p2/8/8/1B5K b - - 2 2").unwrap();
    let passer = |b: &Board| detailed_breakdown(b).passed_pawns[BLACK].1;
    assert_eq!(passer(&attacked) - passer(&escaped), TEMPO);
    assert_flipped_terms_match(
        &detailed_breakdown(&attacked),
        &detailed_breakdown(&attacked.flipped()),
    );

    // Without the rear pawn, attacking the bishop gets no extra credit.
    let lone = Board::from_fen("8/8/5k2/8/1n3p2/8/2B5/7K w - - 1 2").unwrap();
    let away = Board::from_fen("8/8/5k2/8/1n3p2/8/8/1B5K b - - 2 2").unwrap();
    assert_eq!(passer(&lone), passer(&away));
}
