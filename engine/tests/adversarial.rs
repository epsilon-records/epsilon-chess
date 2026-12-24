//! Legal moves in positions built around a single rule.
//!
//! Replay one case with `cargo test --test adversarial ep_exposes_rank`. Give each position a
//! stable test name and list every legal UCI move. Exact lists catch compensating errors that
//! leave a perft count unchanged.

use epsilon_engine::Board;

/// Checks whether the side to move is in check, and its exact set of legal moves.
fn position(fen: &str, checked: bool, moves: &str) {
    let mut board = Board::from_fen(fen).expect(fen);
    assert_eq!(board.in_check(), checked, "check status for {fen}");
    let mut actual: Vec<_> = board.legal_moves().into_iter().map(|m| m.uci()).collect();
    let mut expected: Vec<_> = moves.split_whitespace().collect();
    actual.sort_unstable();
    expected.sort_unstable();
    assert_eq!(actual, expected, "legal moves for {fen}");
}

/// En passant is illegal if it uncovers a check along the rank.
#[test]
fn ep_exposes_rank() {
    // Removing both pawns would expose the king on h5 to the rook.
    position(
        "k7/8/8/r4pPK/8/8/8/8 w - f6 0 2",
        false,
        "g5g6 h5g6 h5h4 h5h6",
    );
}

/// En passant can answer a check by the pawn that just advanced two squares.
#[test]
fn ep_removes_checker() {
    // Black can capture the checking pawn even though it lands on d3.
    position(
        "8/8/8/4k3/3Pp3/8/8/K7 b - d3 0 1",
        true,
        "e4d3 e5d4 e5d5 e5d6 e5e6 e5f4 e5f5 e5f6",
    );
}

/// Castling may not pass over an attacked square.
#[test]
fn castle_through_attack() {
    // Only the transit square f1 is attacked.
    position(
        "k4r2/8/8/8/8/8/8/4K2R w K - 0 1",
        false,
        "e1d1 e1d2 e1e2 h1g1 h1f1 h1h2 h1h3 h1h4 h1h5 h1h6 h1h7 h1h8",
    );
}

/// Castling is allowed when only the rook is attacked.
#[test]
fn castle_with_attacked_rook() {
    position(
        "k6r/8/8/8/8/8/8/4K2R w K - 0 1",
        false,
        "e1d1 e1d2 e1e2 e1f1 e1f2 e1g1 h1g1 h1f1 h1h2 h1h3 h1h4 h1h5 h1h6 h1h7 h1h8",
    );
}

/// Promoting by capturing the checking piece resolves the check.
#[test]
fn promotion_capture_escapes_check() {
    // A quiet promotion leaves the rook checking down the a-file.
    position(
        "r6k/1P6/8/8/8/8/8/K7 w - - 0 1",
        true,
        "a1b1 a1b2 b7a8b b7a8n b7a8q b7a8r",
    );
}

/// No legal move without check.
#[test]
fn stalemate() {
    position("7k/5Q2/6K1/8/8/8/8/8 b - - 0 1", false, "");
}

/// No legal move in check.
#[test]
fn checkmate() {
    position("7k/6Q1/6K1/8/8/8/8/8 b - - 0 1", true, "");
}
