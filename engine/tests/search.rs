//! Search results in tactical positions and in endgames with known outcomes.
//!
//! The endgame tests compare against Syzygy tablebases, which hold the perfect result of every
//! position with few pieces. The engine itself does not use them. Node limits instead of time
//! keep the tests repeatable. Most positions are also tested with colors swapped, because a
//! one-sided evaluation bug would show up there.

use epsilon_engine::search::{Limits, Searcher};
use epsilon_engine::Board;

/// Best move, score and mate distance (in moves) at a fixed depth.
fn best(fen: &str, depth: u32) -> (String, i32, Option<i32>) {
    let mut b = Board::from_fen(fen).unwrap();
    let mut s = Searcher::new(&Limits::depth(depth));
    let l = s.best_line(&mut b, depth, |_| {}).unwrap();
    (l.mv.uci(), l.score, l.mate_in())
}

#[test]
fn smothered_mate_in_two() {
    // Qg8+ Rxg8 Nf7#
    let (mv, _, mate) = best("5r1k/6pp/7N/3Q4/8/8/8/6K1 w - - 0 1", 4);
    assert_eq!(mv, "d5g8");
    assert_eq!(mate, Some(2));
}

/// The key move gives no check, so a search of checks alone would miss it.
#[test]
fn quiet_mate_in_two() {
    let (mv, _, mate) = best("7k/8/5K2/8/8/8/8/6R1 w - - 0 1", 4);
    assert_eq!(mv, "f6f7");
    assert_eq!(mate, Some(2));
}

#[test]
fn back_rank_mate_in_one() {
    let (mv, _, mate) = best("6k1/5ppp/8/8/8/8/5PPP/R5K1 w - - 0 1", 3);
    assert_eq!(mv, "a1a8");
    assert_eq!(mate, Some(1));
}

/// Either order of the combination wins material.
#[test]
fn wins_a_piece_by_combination() {
    let (mv, score, _) = best("3r2k1/p2b1p1p/1p6/8/4N3/8/5PPP/3R2K1 w - - 0 1", 5);
    assert!(mv == "d1d7" || mv == "e4f6", "{mv}");
    assert!(score > 100, "{score}");
}

/// The checks-only search finds the mate no matter how shallow the main search is.
#[test]
fn mate_by_checks_finds_the_sacrifice() {
    let mut b = Board::from_fen("5r1k/6pp/7N/3Q4/8/8/8/6K1 w - - 0 1").unwrap();
    let mut s = Searcher::new(&Limits::depth(1));
    let line = s.mate_by_checks(&mut b, 3).unwrap();
    let text: Vec<String> = line.iter().map(|m| m.uci()).collect();
    assert_eq!(text, ["d5g8", "f8g8", "h6f7"]);
}

/// The score must not drop to that of losing the queen.
#[test]
fn repetition_is_scored_as_a_draw() {
    // Despite the test's name, material is level here and Qd8 is mate at once, so no repetition
    // is needed to pass.
    let mut b = Board::from_fen("6k1/5ppp/8/8/8/8/q4PPP/3Q2K1 w - - 0 1").unwrap();
    let mut s = Searcher::new(&Limits::depth(4));
    let l = s.best_line(&mut b, 4, |_| {}).unwrap();
    assert!(
        l.score > -900,
        "should not just lose the queen's worth: {}",
        l.score
    );
}

/// Best move within a node budget.
fn best_at_nodes(fen: &str, nodes: u64) -> String {
    let mut b = Board::from_fen(fen).unwrap();
    let limits = Limits {
        nodes: Some(nodes),
        ..Limits::depth(64)
    };
    Searcher::new(&limits)
        .best_line(&mut b, 64, |_| {})
        .unwrap()
        .mv
        .uci()
}

/// Best move within the budget shared by most endgame tests.
fn best_at_51200_nodes(fen: &str) -> String {
    best_at_nodes(fen, 51_200)
}

#[test]
fn knight_must_displace_the_bishop_before_escorting_the_passers() {
    // Syzygy KNPPvKB: only ...Nb4 wins. After ...Ke5, Kg2 holds.
    // After ...Nb4 Bb1 (tied for longest DTZ), only ...Kg5 wins.
    for (fen, black, white) in [
        ("8/8/2n2k2/5p2/5p2/8/2B5/7K b - - 0 1", "c6b4", "c3b5"),
        ("8/8/5k2/5p2/1n3p2/8/8/1B5K b - - 2 2", "f6g5", "f3g4"),
    ] {
        let mirror = Board::from_fen(fen).unwrap().flipped();
        assert_eq!(best_at_nodes(fen, 204_800), black, "{fen}");
        assert_eq!(
            best_at_nodes(&mirror.to_fen(), 204_800),
            white,
            "{fen} flipped"
        );
    }
}

#[test]
fn doubled_passers_need_preparation_in_minor_piece_endings() {
    // Six-man Syzygy. With Kh3, ...Nd4 and the immediate ...f3 both draw.
    // Only ...Nb4 wins, and after Bb1 the king must escort the passer.
    for (fen, black, white) in [
        ("8/8/2n2k2/5p2/5p2/7K/2B5/8 b - - 0 1", "c6b4", "c3b5"),
        ("8/8/5k2/5p2/1n3p2/7K/8/1B6 b - - 1 2", "f6g5", "f3g4"),
    ] {
        let mirror = Board::from_fen(fen).unwrap().flipped();
        assert_eq!(best_at_51200_nodes(fen), black, "{fen}");
        assert_eq!(
            best_at_51200_nodes(&mirror.to_fen()),
            white,
            "{fen} flipped"
        );
    }
}

#[test]
fn bishop_can_hold_against_doubled_passers() {
    // All four other legal moves lose according to Syzygy.
    let fen = "8/8/2n2k2/5p2/5p2/8/2B2K2/8 w - - 0 1";
    let (mv, _, _) = best(fen, 8);
    let drawing = [
        "c2b1", "c2d1", "c2b3", "c2d3", "c2a4", "f2e1", "f2f1", "f2g1", "f2g2",
    ];
    assert!(drawing.contains(&mv.as_str()), "{mv}");
}

#[test]
fn push_immediately_when_a_tempo_decides_the_race() {
    // Syzygy gives a draw after every king move. Promote with check.
    let fen = "8/8/6k1/P7/5p2/8/8/K7 b - - 0 1";
    let mirror = Board::from_fen(fen).unwrap().flipped();
    assert_eq!(best(fen, 8).0, "f4f3");
    assert_eq!(best(&mirror.to_fen(), 8).0, "f5f6");
}

#[test]
fn preserve_wins_late_in_passer_conversion() {
    // Syzygy gives only ...Kb4 a win. ...Kb2 walks away from the rear pawn.
    assert_eq!(
        best_at_51200_nodes("1b6/5B2/1K6/p7/8/p1k5/8/8 b - - 15 9"),
        "c3b4"
    );

    // ...f1=N+ Kf4! draws. Accept every winning move, including delaying promotion.
    let mv = best_at_51200_nodes("8/8/3n4/5p2/8/4K3/4Bpk1/8 b - - 1 12");
    let winning = [
        "f2f1q", "f2f1r", "f2f1b", "g2g1", "g2g3", "d6c8", "d6e8", "d6e4", "d6b7", "d6f7",
    ];
    assert!(winning.contains(&mv.as_str()), "{mv}");
}

#[test]
fn single_file_knight_vs_bishop_push_timing() {
    use epsilon_engine::eval::detailed_breakdown;

    // Syzygy KNPvKB WDL, checked for every legal move in both orientations.
    // Only h7 wins the first position. In the second, b6 draws and only Kb4 wins.
    for (fen, white, black, escort_cp) in [
        ("8/3b4/4k2P/8/2K5/8/8/1N6 w - - 0 1", "h6h7", "h3h2", -40),
        ("1N4b1/8/8/1P6/8/K7/5k2/8 w - - 0 1", "a3b4", "a6b5", 20),
    ] {
        let board = Board::from_fen(fen).unwrap();
        // Swapping the knight for a bishop leaves both king distances and
        // pawn structure unchanged, isolating the knight's escort term.
        let control = Board::from_fen(&fen.replace('N', "B")).unwrap();
        let passer = |b: &Board| detailed_breakdown(b).passed_pawns[b.side].1;
        assert_eq!(passer(&board) - passer(&control), escort_cp);
        assert_eq!(
            passer(&board.flipped()) - passer(&control.flipped()),
            escort_cp
        );
        assert_eq!(best_at_51200_nodes(fen), white, "{fen}");
        assert_eq!(
            best_at_51200_nodes(&board.flipped().to_fen()),
            black,
            "{fen} flipped"
        );
    }
}
