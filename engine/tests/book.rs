//! Opening book and opening names.

use epsilon_engine::board::Board;
use epsilon_engine::book;
use epsilon_engine::game::Game;
use epsilon_engine::procedure::{ProcedureEngine, ProcedureLimits, Source};

#[test]
fn book_is_loaded() {
    assert!(book::size() > 1000, "book has {} positions", book::size());
}

/// Every weighted choice from the start position is a legal move.
#[test]
fn start_position_has_book_moves_and_they_are_legal() {
    let mut b = Board::start();
    for seed in 1..50u64 {
        let m = book::book_move(&mut b, seed).expect("start position is in the book");
        assert!(b.legal_moves().contains(&m));
    }
}

/// A book move is labelled as such in the decision.
#[test]
fn engine_plays_from_the_book_and_says_so() {
    let b = Board::start();
    let limits = ProcedureLimits {
        use_book: true,
        ..ProcedureLimits::fixed(2)
    };
    let d = ProcedureEngine::new(limits).decide(&b).unwrap();
    assert_eq!(d.source, Source::Book);
    assert!(d.summary.contains("book"), "{}", d.summary);
}

/// The fixed-depth limits used for analysis leave the book out.
#[test]
fn book_is_off_when_not_asked_for() {
    let b = Board::start();
    let d = ProcedureEngine::new(ProcedureLimits::fixed(2))
        .decide(&b)
        .unwrap();
    assert_ne!(d.source, Source::Book);
}

/// A game is named after the latest named position it passed through.
#[test]
fn games_are_named() {
    let mut g = Game::new(epsilon_engine::board::START_FEN).unwrap();
    for m in ["e2e4", "e7e5", "g1f3", "b8c6", "f1c4"] {
        assert!(g.play_uci(m), "{m}");
    }
    let (eco, name) = g.opening().expect("named");
    assert_eq!(eco, "C50");
    assert!(name.starts_with("Italian Game"), "{name}");
    // The name stays after the game leaves theory.
    for m in ["a7a6", "a2a3", "h7h6", "h2h3"] {
        assert!(g.play_uci(m), "{m}");
    }
    assert!(g.opening().is_some());
}
