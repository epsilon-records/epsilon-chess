//! The command-line interface, tested through the real binary.

use std::io::Write;
use std::process::{Command, Output, Stdio};

/// Runs the binary with arguments and standard input, and collects its output.
fn run(args: &[&str], input: &str) -> Output {
    let mut child = Command::new(env!("CARGO_BIN_EXE_epsilon-engine"))
        .args(args)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    child
        .stdin
        .take()
        .unwrap()
        .write_all(input.as_bytes())
        .unwrap();
    child.wait_with_output().unwrap()
}

/// Runs the binary, expects success and returns standard output.
fn ok(args: &[&str], input: &str) -> String {
    let output = run(args, input);
    assert!(
        output.status.success(),
        "{args:?}: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    String::from_utf8(output.stdout).unwrap()
}

/// Without arguments, or with `uci`, the binary speaks UCI.
#[test]
fn shell_help_version_and_uci_compatibility() {
    assert!(ok(&["--help"], "").contains("play"));
    assert_eq!(ok(&["--version"], "").trim(), env!("CARGO_PKG_VERSION"));
    for args in [&[][..], &["uci"][..]] {
        let text = ok(args, "uci\nisready\nhelp\nquit\n");
        assert!(text.starts_with("id name Epsilon Chess"));
        assert!(text.contains("uciok\nreadyok\nUCI:"));
    }
}

/// Moves in algebraic and UCI notation, castling, en passant and underpromotion.
#[test]
fn replay_and_special_moves() {
    assert_eq!(
        ok(&["fen", "--moves", "e4", "e7e5", "Nf3"], ""),
        ok(&["fen", "--moves", "e2e4 e5 g1f3"], "")
    );
    assert!(ok(&["moves", "--moves", "e4"], "").contains("e7e5  e5"));
    assert!(ok(&["fen", "--moves", "e4 e5 Nf3 Nc6 Bc4 Bc5 O-O"], "").contains("RNBQ1RK1 b"));
    assert!(ok(&["fen", "--moves", "e4 a6 e5 d5 exd6"], "").contains("p2P4"));
    let fen = "7k/P7/8/8/8/8/8/4K3 w - - 0 1";
    assert!(ok(&["fen", "--fen", fen, "--moves", "a7a8n"], "").starts_with("N6k/"));
    assert!(ok(&["perft", "3"], "").contains("8902 nodes"));
}

/// Decisions as text and JSON, and the output when the game is over.
#[test]
fn decisions_and_terminal_positions() {
    let fen = "6k1/5ppp/8/8/8/8/5PPP/R5K1 w - - 0 1";
    assert_eq!(
        ok(&["bestmove", "--depth", "3", "--fen", fen], "").trim(),
        "a1a8"
    );
    let json = ok(&["analyze", "--fen", fen, "--depth", "3", "--json"], "");
    assert!(json.contains(r#""decision":{"uci":"a1a8""#));
    assert!(json.contains(r#""notes":["#));
    let mate = "f3 e5 g4 Qh4#";
    assert_eq!(ok(&["bestmove", "--moves", mate], "").trim(), "0000");
    assert!(ok(&["analyze", "--json", "--moves", mate], "").contains(r#""decision":null"#));
    assert!(ok(&["status", "--json", "--moves", mate], "").contains(r#""winner":"black""#));
    assert!(ok(&["pgn", "--moves", mate], "").contains("1. f3 e5 2. g4 Qh4# 0-1"));
}

/// A game that starts with Black uses the "17..." form of move number.
#[test]
fn pgn_preserves_black_start() {
    let fen = "4k3/6pp/2P5/8/8/8/8/4K3 b - - 0 17";
    let pgn = ok(&["pgn", "--fen", fen, "--moves", "h6 c7"], "");
    assert!(pgn.contains(fen));
    assert!(pgn.contains("17... h6 18. c7 *"));
}

/// Usage errors exit with status 2, write to standard error and print nothing to standard
/// output.
#[test]
fn cli_errors_are_nonzero_and_never_emit_partial_output() {
    for args in [
        &["unknown"][..],
        &["play", "--side", "bad"],
        &["perft", "-1"],
        &["status", "--fen", "bad"],
        &["bestmove", "--depth", "0"],
        &["play", "--elo", "999"],
        &["fen", "--moves", "e4", "e5", "e4"],
        &["analyze", "--depth", "3", "--movetime", "10"],
        &["moves", "--depth", "4"],
        &["status", "--moves"],
        &["fen", "--moves", "f3 e5 g4 Qh4# e4"],
        &["play", "--side", "both", "--side", "white"],
    ] {
        let output = run(args, "");
        assert_eq!(output.status.code(), Some(2), "{args:?}");
        assert!(output.stdout.is_empty());
        assert!(!output.stderr.is_empty());
    }
}

/// Undo takes back the human's move and the engine's reply together. Redo restores both without
/// a new search.
#[test]
fn play_undoes_and_replays_engine_reply_without_searching_again() {
    let output = ok(&["play", "--depth", "1"], "e4\nundo\nredo\nhistory\nquit\n");
    assert_eq!(output.matches("Epsilon plays").count(), 1);
    let boards: Vec<_> = output.lines().filter(|l| l.starts_with("Fen:")).collect();
    assert_eq!(boards.len(), 4);
    assert_eq!(boards[0], boards[2]);
    assert_eq!(boards[1], boards[3]);
    assert!(output.contains("moves e2e4 "));
    let black = ok(&["play", "--side", "black", "--depth", "1"], "undo\nquit\n");
    assert!(black.contains("Black to move"));
    assert!(black.contains("Nothing to undo."));
}

/// Playing both sides: an illegal move, a draw claimed with an intended move, a new game and a
/// resignation.
#[test]
fn play_local_draw_claim_new_and_resignation() {
    let text = ok(
        &["play", "--side", "both"],
        "e5\nNf3\nNf6\nNg1\nNg8\nNf3\nNf6\nNg1\nclaim Ng8\nhistory\nnew\nresign\n",
    );
    assert!(text.contains("illegal move"));
    assert!(text.contains("Draw by threefold repetition."));
    assert!(text.contains("Nf3 Nf6 Ng1 Ng8 Nf3 Nf6 Ng1\n"));
    assert!(text.contains("White resigns. Black wins."));
}
