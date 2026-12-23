//! Emits the same numeric evaluation consumed by Game Analysis for each position command.
use std::io::{self, BufRead, Write};

use epsilon_engine::{
    procedure::{ProcedureEngine, ProcedureLimits},
    Board,
};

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
        if writeln!(output, "{evaluation}").is_err() || output.flush().is_err() {
            break;
        }
    }
}
