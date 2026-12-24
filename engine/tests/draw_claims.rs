//! Draws by claim (threefold repetition, 50 moves) and automatic draws (fivefold repetition, 75
//! moves).

use epsilon_engine::{Board, Game, GameResult, START_FEN};

/// Four plies that return to the starting position.
const CYCLE: [&str; 4] = ["g1f3", "g8f6", "f3g1", "f6g8"];

/// A threefold repetition only counts when claimed and can be undone. The fifth occurrence ends
/// the game by itself.
#[test]
fn repetition_claims_are_optional_and_undoable() {
    let mut game = Game::new(START_FEN).unwrap();
    for ply in 0..16 {
        assert_eq!(game.result(), None);
        if ply < 8 {
            assert!(!game.claim_draw(None));
        }
        // The next move would produce the third occurrence. Claiming with it must not play it.
        if ply == 7 {
            let before = game.position_command();
            assert!(!game.claim_draw(Some("f6g5"))); // illegal
            assert!(!game.claim_draw(Some("f6h5"))); // legal, no repetition
            assert!(game.claim_draw(Some("f6g8")));
            assert_eq!(game.result(), Some(GameResult::ThreefoldRepetition));
            assert_eq!(game.position_command(), before);
            assert!(!game.play_uci("f6g8"));
            game.undo();
            assert_eq!(game.position_command(), before);
        }
        // Third and fourth occurrence on the board.
        if ply == 8 || ply == 12 {
            assert!(game.claim_draw(None));
            assert_eq!(game.adjudication, Some(GameResult::ThreefoldRepetition));
            game.undo();
            assert_eq!(game.moves.len(), ply);
        }
        assert!(game.play_uci(CYCLE[ply % 4]));
    }
    assert_eq!(game.result(), Some(GameResult::FivefoldRepetition));
    assert!(!game.claim_draw(None));
    game.undo();
    assert_eq!(game.result(), None);
    assert!(game.play_uci("f6g8"));
    assert_eq!(game.result(), Some(GameResult::FivefoldRepetition));
}

/// A claim needs 100 plies without a capture or pawn move, including the declared move.
#[test]
fn fifty_move_claims_require_a_legal_non_resetting_move() {
    let mut game = Game::new("7k/8/8/8/8/r7/1P6/R5K1 w - - 98 50").unwrap();
    assert!(!game.claim_draw(Some("g1f1")));
    assert!(game.play_uci("g1f1"));
    assert!(!game.claim_draw(None));
    assert!(!game.claim_draw(Some("a3a1"))); // capture
    assert!(!game.claim_draw(Some("h8h6"))); // illegal
    assert!(game.claim_draw(Some("h8g8")));
    assert_eq!(game.result(), Some(GameResult::FiftyMoveRule));
    game.undo();
    assert!(game.play_uci("h8g8"));
    assert_eq!(game.result(), None);
    assert!(!game.claim_draw(Some("b2b3")));
    assert!(!game.claim_draw(Some("a1a3")));
    assert!(game.claim_draw(None));
    assert_eq!(game.result(), Some(GameResult::FiftyMoveRule));
    game.undo();
    assert!(game.play_uci("b2b3"));
    assert_eq!(game.current().halfmove, 0);
    assert!(!game.claim_draw(None));
}

/// The 75-move rule applies automatically, but checkmate on the last move takes precedence.
#[test]
fn seventy_five_moves_is_automatic_but_mate_wins() {
    let mut game = Game::new("7k/8/5KQ1/8/8/8/8/8 w - - 149 76").unwrap();
    assert_eq!(game.result(), None);
    assert!(game.play_uci("g6g5"));
    assert_eq!(game.result(), Some(GameResult::SeventyFiveMoveRule));
    assert!(!game.claim_draw(None));
    game.undo();
    assert!(game.play_uci("g6g7"));
    assert_eq!(game.result(), Some(GameResult::Checkmate { winner: 0 }));
    assert!(!game.claim_draw(None));
}

/// Positions are the same if side to move, castling rights and possible en passant captures are
/// the same. The move counters do not matter.
#[test]
fn repetition_uses_rights_turn_and_only_legal_en_passant() {
    fn key(fen: &str) -> String {
        Board::from_fen(fen).unwrap().repetition_key()
    }
    let base = "4k3/8/8/8/8/8/8/4K2R w K - 0 1";
    assert_ne!(key(base), key(&base.replace(" K ", " - ")));
    assert_ne!(key(base), key(&base.replace(" w ", " b ")));
    assert_eq!(key(base), key(&base.replace("0 1", "42 99")));
    let legal = "k7/8/8/3pP3/8/8/8/4K3 w - d6 0 1";
    assert_ne!(key(legal), key(&legal.replace("d6", "-")));
    // The pawn is pinned by the rook on e8, so the capture is not legal and the square does not
    // count.
    let pinned = "k3r3/8/8/3pP3/8/8/8/4K3 w - d6 0 1";
    assert_eq!(key(pinned), key(&pinned.replace("d6", "-")));
}

/// A lost castling right makes the position different, although the pieces look the same.
#[test]
fn returning_rook_does_not_restore_castling_rights() {
    let mut game = Game::new("4k1n1/8/8/8/8/8/8/4K2R w K - 0 1").unwrap();
    let cycle = ["h1h2", "g8f6", "h2h1", "f6g8"];
    for uci in cycle.iter().cycle().take(8) {
        assert!(game.play_uci(uci));
    }
    assert!(!game.claim_draw(None)); // only two returns without the right
    assert!(game.claim_draw(Some("h1h2"))); // third occurrence with the rook on h2
}

/// The C interface lists the valid claims, and none after the game has ended.
#[test]
fn bridge_offers_only_valid_claims_and_clears_them_on_completion() {
    use epsilon_engine::ffi::ec_game_claim_draw;
    use epsilon_engine::ffi::{ec_game_state, ec_string_free};
    use std::ffi::{CStr, CString};

    fn state(game: &Game) -> String {
        // SAFETY: `game` is a live reference, and the returned string is freed exactly once,
        // after copying it.
        unsafe {
            let text = ec_game_state(game);
            assert!(!text.is_null());
            let json = CStr::from_ptr(text).to_str().unwrap().to_owned();
            ec_string_free(text);
            json
        }
    }

    let mut game = Game::new(START_FEN).unwrap();
    for uci in CYCLE.iter().cycle().take(7) {
        assert!(state(&game).contains(r#""drawClaims":[]"#));
        assert!(game.play_uci(uci));
    }
    assert!(state(&game)
        .contains(r#""drawClaims":[{"uci":"f6g8","reason":"Draw by threefold repetition."}]"#));
    let intended = CString::new("f6g8").unwrap();
    // SAFETY: `game` is live, and both string arguments are null or point to a live C string.
    unsafe {
        assert!(!ec_game_claim_draw(&mut game, std::ptr::null()));
        assert!(ec_game_claim_draw(&mut game, intended.as_ptr()));
    }
    assert!(state(&game).contains(r#""legal":[],"drawClaims":[]"#));
    game.undo();
    assert!(game.play_uci("f6g8"));
    assert!(state(&game)
        .contains(r#""drawClaims":[{"uci":null,"reason":"Draw by threefold repetition."}"#));
    // SAFETY: as above. The byte array is NUL-terminated and lives to the end of the statement.
    // It is not valid UTF-8 on purpose.
    unsafe {
        assert!(!ec_game_claim_draw(&mut game, [0xffu8, 0].as_ptr().cast()));
        assert!(ec_game_claim_draw(&mut game, std::ptr::null()));
    }
    assert!(state(&game).contains(r#""adjudicated":true"#));
}
