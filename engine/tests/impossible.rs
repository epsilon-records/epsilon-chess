//! Impossible positions must be refused with an error, never crash the engine.
//!
//! Move generation relies on pawns staying off the first and last ranks, on both kings being
//! safe from capture and on a bounded number of moves. Every entry point that accepts a
//! position from outside therefore has to refuse one that breaks these rules.

use epsilon_engine::{ffi, Board, Game};
use std::ffi::{CStr, CString};
use std::io::Write;
use std::process::{Command, Stdio};
use std::ptr::null;

/// Positions that no game can reach. The first three used to crash the engine.
const IMPOSSIBLE: [&str; 6] = [
    // A pawn on its last rank.
    "P3k3/8/8/8/8/8/8/4K3 w - - 0 1",
    // The side to move could capture the king.
    "4k3/4R3/8/8/8/8/8/4K3 w - - 0 1",
    // More moves than the move list can hold.
    "QQQQQQQQ/Q6Q/Q6Q/Q6Q/Q6Q/QQ5Q/ppQ4Q/kbQQQQQK w - - 0 1",
    // A pawn behind its starting rank.
    "4k3/8/8/8/8/8/8/P3K3 w - - 0 1",
    // A castling right without its rook.
    "4k3/8/8/8/8/8/8/4K3 w K - 0 1",
    // An en passant square without a pushed pawn.
    "4k3/8/8/8/8/8/8/4K3 w - e6 0 1",
];

/// The game model and the position command refuse them.
#[test]
fn library_refuses_impossible_positions() {
    for fen in IMPOSSIBLE {
        assert!(Game::new(fen).is_none(), "{fen}");
        for command in [format!("fen {fen}"), format!("fen {fen} moves e1d1")] {
            assert!(
                Board::from_position_command(&command).is_none(),
                "{command}"
            );
        }
    }
}

/// Programs may leave out the counters or keep a wrong one, and castling rights may come in any
/// order. None of this makes the position impossible.
#[test]
fn abbreviated_positions_are_still_accepted() {
    for fen in [
        "4k3/8/8/8/8/8/8/4K2R w K -",
        "r3k2r/8/8/8/8/8/8/R3K2R w qkQK - 3 9",
        "4k3/8/8/4p3/8/8/8/4K3 w - e6",
        "r3k2r/8/8/8/3pP3/8/8/R3K2R b KQkq e3 17 42",
    ] {
        assert!(Game::new(fen).is_some(), "{fen}");
        assert!(
            Board::from_position_command(&format!("fen {fen}")).is_some(),
            "{fen}"
        );
    }
}

/// The C interface returns its error value for every function that takes a position.
#[test]
fn ffi_refuses_impossible_positions() {
    for fen in IMPOSSIBLE {
        let text = CString::new(fen).unwrap();
        let command = CString::new(format!("fen {fen}")).unwrap();
        let (text, command) = (text.as_ptr(), command.as_ptr());
        let mv = CString::new("e1d1").unwrap();
        // SAFETY: all pointers come from live C strings, or are null where that is allowed.
        unsafe {
            assert!(ffi::ec_game_new(text).is_null(), "{fen}");
            assert!(ffi::ec_decide(command, 2, 0, 0, false).is_null(), "{fen}");
            assert!(ffi::ec_decide_with_style(command, 2, 0, 0, false, 1).is_null());
            assert!(ffi::ec_decide_with_elo(command, 2, 0, 0, false, 0, 1500).is_null());
            assert!(!ffi::ec_accepts_draw(command, 0, 2, 0), "{fen}");
            assert!(!ffi::ec_has_mating_material(text, 0), "{fen}");
            assert!(
                ffi::ec_move_quality(command, mv.as_ptr()).is_null(),
                "{fen}"
            );
            assert!(ffi::ec_move_quality(command, null()).is_null(), "{fen}");
            // The editor's check says why.
            let reason = ffi::ec_setup_error(text);
            assert!(!reason.is_null() && !CStr::from_ptr(reason).to_bytes().is_empty());
            ffi::ec_string_free(reason);
        }
    }
}

/// The UCI program explains the refusal, keeps the previous position and goes on answering.
#[test]
fn uci_reports_impossible_positions_and_continues() {
    let mut engine = Command::new(env!("CARGO_BIN_EXE_epsilon-engine"))
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    let mut input = engine.stdin.take().unwrap();
    writeln!(input, "setoption name OwnBook value false").unwrap();
    for fen in IMPOSSIBLE {
        // Failing to write means that the engine is gone; the output below shows it.
        let _ = writeln!(
            input,
            "position startpos\nposition fen {fen}\ngo perft 1\nisready"
        );
    }
    let _ = writeln!(input, "quit");
    let output = engine.wait_with_output().unwrap();
    let text = String::from_utf8(output.stdout).unwrap();
    assert!(output.status.success(), "{}\n{text}", output.status);
    let count = |start: &str| text.lines().filter(|line| line.starts_with(start)).count();
    assert_eq!(count("readyok"), IMPOSSIBLE.len(), "{text}");
    assert_eq!(
        count("info string position refused: "),
        IMPOSSIBLE.len(),
        "{text}"
    );
}
