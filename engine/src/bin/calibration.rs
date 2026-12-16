//! Emits the same numeric evaluation consumed by Game Analysis for each position command.
use std::io::{self, BufRead, Write};

use epsilon_engine::{Board, procedure::{ProcedureEngine, ProcedureLimits}};

fn main() {
    let depth = std::env::args().nth(1).and_then(|value| value.parse::<u32>().ok()).unwrap_or(4);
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
