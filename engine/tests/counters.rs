//! The halfmove clock and the move number at their upper limit. Both are `u16` and must
//! saturate instead of overflowing, and unmaking a move must restore them exactly.

use epsilon_engine::{Board, Game, Limits, Searcher};

/// The move number stays at its maximum while the halfmove clock goes on counting.
#[test]
fn game_continues_across_fullmove_limit() {
    let mut game = Game::new("7k/8/8/8/8/8/8/R6K b - - 0 65534").unwrap();
    for mv in ["h8g8", "a1a2", "g8f8", "a2a3"] {
        assert!(game.play_uci(mv));
        assert_eq!(game.current().fullmove, u16::MAX);
    }
    assert_eq!(game.current().halfmove, 4);
}

/// Saturated counters cannot be restored by subtracting, so undo has to use saved values.
#[test]
fn trial_moves_restore_both_counters() {
    for counters in ["65534 65534", "65535 65535"] {
        let fen = format!("7k/8/8/8/8/8/8/R6K b - - {counters}");
        let mut board = Board::from_fen(&fen).unwrap();
        let mv = board.parse_uci("h8g8").unwrap();
        board.make(mv);
        assert_eq!((board.halfmove, board.fullmove), (u16::MAX, u16::MAX));
        board.make_null();
        board.unmake_null();
        assert!(board.has_legal_move());
        assert_eq!((board.halfmove, board.fullmove), (u16::MAX, u16::MAX));
        board.unmake();
        assert_eq!(board.to_fen(), fen);
    }
}

/// The same through real searches, including check extensions and null moves.
#[test]
fn search_restores_counters_after_check_and_quiet_replies() {
    let mut searcher = Searcher::new(&Limits::depth(3));
    for counters in ["0 65534", "65534 65535", "65535 65535"] {
        let fen = format!("7k/8/8/8/8/8/8/R6K w - - {counters}");
        let mut board = Board::from_fen(&fen).unwrap();
        let check = board.parse_uci("a1a8").unwrap();
        for depth in [1, 3] {
            searcher.score_of(&mut board, check, depth);
            assert_eq!(board.to_fen(), fen);
        }
        assert!(searcher.best_line(&mut board, 3, |_| {}).is_some());
        assert_eq!(board.to_fen(), fen);
    }
}
