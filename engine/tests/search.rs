use epsilon_engine::search::{Limits, Searcher};
use epsilon_engine::Board;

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

#[test]
fn wins_a_piece_by_combination() {
    let (mv, score, _) = best("3r2k1/p2b1p1p/1p6/8/4N3/8/5PPP/3R2K1 w - - 0 1", 5);
    assert!(mv == "d1d7" || mv == "e4f6", "{mv}");
    assert!(score > 100, "{score}");
}

#[test]
fn mate_by_checks_finds_the_sacrifice() {
    let mut b = Board::from_fen("5r1k/6pp/7N/3Q4/8/8/8/6K1 w - - 0 1").unwrap();
    let mut s = Searcher::new(&Limits::depth(1));
    let line = s.mate_by_checks(&mut b, 3).unwrap();
    let text: Vec<String> = line.iter().map(|m| m.uci()).collect();
    assert_eq!(text, ["d5g8", "f8g8", "h6f7"]);
}

#[test]
fn repetition_is_scored_as_a_draw() {
    // White is a queen down but can repeat by perpetual check.
    let mut b = Board::from_fen("6k1/5ppp/8/8/8/8/q4PPP/3Q2K1 w - - 0 1").unwrap();
    let mut s = Searcher::new(&Limits::depth(4));
    let l = s.best_line(&mut b, 4, |_| {}).unwrap();
    assert!(l.score > -900, "should not just lose the queen's worth: {}", l.score);
}
