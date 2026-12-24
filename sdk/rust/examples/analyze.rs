//! Explain the engine's move: `cargo run --example analyze -- e4 e5 Nf3`
//!
//! Needs a running `epsilon-api`; set `EPSILON_API_URL` to use another address.

use epsilon_chess_sdk::{Client, Error, SearchRequest, DEFAULT_BASE_URL};

fn main() -> Result<(), Error> {
    let url = std::env::var("EPSILON_API_URL").unwrap_or_else(|_| DEFAULT_BASE_URL.into());
    let client = Client::new(url)?;
    // The arguments are the moves from the standard start position, in SAN or UCI notation.
    let request = SearchRequest::new()
        .moves(std::env::args().skip(1))
        .depth(4);
    match client.analyze(&request) {
        Ok(analysis) => match analysis.decision {
            Some(decision) => {
                println!(
                    "{} ({}): {}",
                    decision.san, decision.label, decision.summary
                );
                for note in decision.notes {
                    println!("  {}. {}: {}", note.step, note.title, note.text);
                }
            }
            None => println!("The game is over."),
        },
        Err(error) => {
            // Busy servers and refused connections are worth another try; a rejected request is
            // not.
            if error.is_retryable() {
                eprintln!("Try again shortly.");
            } else if let Error::Api(rejection) = &error {
                eprintln!("Rejected ({}): {}", rejection.code, rejection.message);
            }
            return Err(error);
        }
    }
    Ok(())
}
