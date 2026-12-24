//! Static exchange evaluation, null move, flip, WDL odds, skill levels, MultiPV and threads.

use std::sync::Arc;

use epsilon_engine::search::{
    search_threads, Limits, RootOptions, SearchControl, SearchInfo, Searcher, TranspositionTable,
};
use epsilon_engine::strength::{wdl, Skill};
use epsilon_engine::Board;

/// Whether the exchange started by `uci` wins at least `threshold` centipawns.
fn see(fen: &str, uci: &str, threshold: i32) -> bool {
    let mut b = Board::from_fen(fen).unwrap();
    let m = b.parse_uci(uci).unwrap();
    b.see_ge(m, threshold)
}

#[test]
fn static_exchange() {
    // Pawn takes an undefended knight: wins about a knight.
    assert!(see("4k3/8/8/3n4/4P3/8/8/4K3 w - - 0 1", "e4d5", 300));
    // Queen takes a pawn defended by a pawn: loses the queen for a pawn.
    assert!(!see("4k3/8/2p5/3p4/8/8/8/3QK3 w - - 0 1", "d1d5", 0));
    // Rook takes a rook defended by a rook, with a second rook behind (x-ray): even trade.
    assert!(see("3rk3/3r4/8/8/8/8/3R4/3RK3 w - - 0 1", "d2d7", 0));
    // A quiet move onto a square a pawn attacks loses the piece.
    assert!(!see("4k3/8/4p3/8/8/8/8/3QK3 w - - 0 1", "d1d5", 0));
    assert!(see("4k3/8/8/8/8/8/8/3QK3 w - - 0 1", "d1d5", 0));
}

/// A null move passes the turn, clears the en passant square and can be undone.
#[test]
fn null_move_restores_the_position() {
    let mut b =
        Board::from_fen("rnbqkbnr/pppp1ppp/8/4p3/4P3/8/PPPP1PPP/RNBQKBNR w KQkq e6 0 2").unwrap();
    let (fen, hash) = (b.to_fen(), b.hash);
    b.make_null();
    assert_eq!(b.side, 1);
    assert_eq!(b.en_passant, -1);
    assert_ne!(b.hash, hash);
    b.unmake_null();
    assert_eq!((b.to_fen(), b.hash), (fen, hash));
}

/// Swapping colors and mirroring the ranks gives an equivalent position.
#[test]
fn flip_mirrors_the_position() {
    let b = Board::from_fen("r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1")
        .unwrap();
    let f = b.flipped();
    assert_eq!(
        f.to_fen(),
        "r3k2r/pppbbppp/2n2q1P/1P2p3/3pn3/BN2PNP1/P1PPQPB1/R3K2R b KQkq - 0 1"
    );
    assert_eq!(f.flipped().to_fen(), b.to_fen());
    // Evaluation is symmetric: the flipped position scores the same for its side to move.
    assert_eq!(
        epsilon_engine::eval::evaluate(&b),
        epsilon_engine::eval::evaluate(&f)
    );
}

/// Win, draw and loss odds add up to 1000 and depend on the score and the material left.
#[test]
fn wdl_odds() {
    let (w, d, l) = wdl(0, 4000);
    assert_eq!(w, l);
    assert_eq!(w + d + l, 1000);
    let (w2, _, l2) = wdl(300, 4000);
    assert!(w2 > 500 && l2 < 50);
    // The same edge converts more often with less material.
    assert!(wdl(150, 500).0 > wdl(150, 6000).0);
    assert_eq!(wdl(epsilon_engine::search::MATE - 3, 0), (1000, 0, 0));
}

/// Higher ratings map to higher levels, and no rating target reaches full strength.
#[test]
fn skill_levels() {
    assert!(Skill::from_elo(1000).level < Skill::from_elo(2000).level);
    assert!(!Skill::from_elo(2400).is_full());
    assert!(Skill::FULL.is_full());
    assert_eq!(Skill::FULL.multipv(), 1);
    assert!(Skill { level: 0 }.max_depth() < Skill { level: 10 }.max_depth());
}

/// Three distinct lines in score order, and a search restricted to one root move.
#[test]
fn multipv_and_searchmoves() {
    let b = Board::from_fen("r1b2rk1/2q1bppp/p2p1n2/np2p3/3PP3/2P2N1P/PPB2PP1/RNBQR1K1 w - - 0 12")
        .unwrap();
    let tt = Arc::new(TranspositionTable::new(8));
    let control = SearchControl::new(&Limits::depth(6));
    let opts = RootOptions {
        multipv: 3,
        ..RootOptions::default()
    };
    let lines = search_threads(
        &b,
        &tt,
        &control,
        1,
        6,
        &opts,
        &|_: &mut Searcher| {},
        &mut |_: &SearchInfo| {},
    );
    assert_eq!(lines.len(), 3);
    assert!(lines[0].score >= lines[1].score && lines[1].score >= lines[2].score);
    assert!(lines[0].mv != lines[1].mv && lines[1].mv != lines[2].mv);

    let mut bb = b.clone();
    let only = bb.parse_uci("h3h4").unwrap();
    let control = SearchControl::new(&Limits::depth(5));
    let opts = RootOptions {
        searchmoves: vec![only],
        ..RootOptions::default()
    };
    let lines = search_threads(
        &b,
        &tt,
        &control,
        1,
        5,
        &opts,
        &|_: &mut Searcher| {},
        &mut |_: &SearchInfo| {},
    );
    assert_eq!(lines[0].mv, only);
}

/// Several threads sharing one table still report the mate.
#[test]
fn threads_agree_on_a_mate() {
    let b = Board::from_fen("5r1k/6pp/7N/3Q4/8/8/8/6K1 w - - 0 1").unwrap();
    let tt = Arc::new(TranspositionTable::new(8));
    let control = SearchControl::new(&Limits::depth(6));
    let lines = search_threads(
        &b,
        &tt,
        &control,
        3,
        6,
        &RootOptions::default(),
        &|_: &mut Searcher| {},
        &mut |_: &SearchInfo| {},
    );
    assert_eq!(lines[0].mv.uci(), "d5g8");
    assert_eq!(lines[0].mate_in(), Some(2));
}

/// Searching fills the transposition table, and clearing empties it.
#[test]
fn transposition_table_is_used_and_cleared() {
    let mut b = Board::start();
    let mut s = Searcher::new(&Limits::depth(7));
    s.best_line(&mut b, 7, |_| {});
    assert!(s.hashfull() > 0);
    s.table().clear();
    assert_eq!(s.hashfull(), 0);
}
