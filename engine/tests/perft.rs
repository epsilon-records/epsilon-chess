//! Move generation tests by perft: the number of legal move sequences of a given length.
//!
//! The expected counts are the published values for these positions, known in the chess
//! programming community as Kiwipete and positions 3 to 5. They are dense with castling, en
//! passant, promotions and pins, so nearly every rules mistake changes a count.

use epsilon_engine::{Board, START_FEN};

/// Counts the leaf positions at `depth`.
fn perft(fen: &str, depth: u32) -> u64 {
    Board::from_fen(fen).unwrap().perft(depth)
}

const KIWIPETE: &str = "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1";
const POSITION3: &str = "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1";
const POSITION4: &str = "r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq - 0 1";
const POSITION5: &str = "rnbq1k1r/pp1Pbppp/2p5/8/2B5/8/PPP1NnPP/RNBQK2R w KQ - 1 8";

#[test]
fn start_position() {
    assert_eq!(perft(START_FEN, 1), 20);
    assert_eq!(perft(START_FEN, 3), 8_902);
    assert_eq!(perft(START_FEN, 5), 4_865_609);
}

#[test]
fn kiwipete() {
    assert_eq!(perft(KIWIPETE, 1), 48);
    assert_eq!(perft(KIWIPETE, 3), 97_862);
    assert_eq!(perft(KIWIPETE, 4), 4_085_603);
}

#[test]
fn position3() {
    assert_eq!(perft(POSITION3, 5), 674_624);
}

#[test]
fn position4() {
    assert_eq!(perft(POSITION4, 4), 422_333);
}

#[test]
fn position5() {
    assert_eq!(perft(POSITION5, 4), 2_103_487);
}

/// Making and unmaking two plies leaves the position and its hash unchanged.
#[test]
fn fen_round_trip_and_hash_restored() {
    for fen in [START_FEN, KIWIPETE, POSITION3, POSITION4, POSITION5] {
        let mut b = Board::from_fen(fen).unwrap();
        assert_eq!(b.to_fen(), fen);
        let (hash, fen0) = (b.hash, b.to_fen());
        for m in b.legal_moves() {
            b.make(m);
            for r in b.legal_moves() {
                b.make(r);
                b.unmake();
            }
            b.unmake();
        }
        assert_eq!(b.hash, hash);
        assert_eq!(b.to_fen(), fen0);
    }
}

/// The hash updated move by move equals one computed from scratch.
#[test]
fn incremental_hash_matches_a_fresh_one() {
    let mut b = Board::from_fen(KIWIPETE).unwrap();
    for m in b.legal_moves() {
        b.make(m);
        let fresh = Board::from_fen(&b.to_fen()).unwrap();
        // En passant keys only differ when the FEN keeps a square; compare where both agree.
        if fresh.en_passant == b.en_passant {
            assert_eq!(fresh.hash, b.hash, "{}", m.uci());
        }
        b.unmake();
    }
}
