//! Emits the same numeric evaluation consumed by Game Analysis for each position command.
//!
//! Reads one position command per line ("startpos moves …" or "fen …") from standard input and
//! writes one line each: the formatted evaluation, or `null` if there is none (invalid input,
//! no legal move or a decision without a score). The only argument is the search depth in
//! plies, 4 by default. The search has a fixed depth and no clock, so results are repeatable.

use std::io::{self, BufRead, Write};

use epsilon_engine::{
    procedure::{ProcedureEngine, ProcedureLimits},
    Board,
};

/// Answers line by line and flushes each time, so a parent process can use it interactively.
fn main() {
    let depth = match std::env::args().nth(1) {
        None => 4,
        Some(value) => match value.parse::<u32>() {
            Ok(depth) if depth > 0 => depth,
            _ => {
                eprintln!("invalid calibration depth '{value}': expected a positive integer");
                std::process::exit(2);
            }
        },
    };
    let engine = ProcedureEngine::new(ProcedureLimits::fixed(depth));
    let stdin = io::stdin();
    let stdout = io::stdout();
    let mut output = stdout.lock();

    for line in stdin.lock().lines() {
        let Ok(position) = line else { break };
        let evaluation = Board::from_position_command(&position)
            .and_then(|board| engine.decide(&board))
            .and_then(|decision| decision.evaluation)
            .unwrap_or_else(|| "null".to_string());
        // A failed write means that the reader is gone.
        if writeln!(output, "{evaluation}").is_err() || output.flush().is_err() {
            break;
        }
    }
}
