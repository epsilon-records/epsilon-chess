//! Play a short engine game, then print its PGN: `cargo run --example self_play`
//!
//! Needs a running `epsilon-api`; set `EPSILON_API_URL` to use another address.

use epsilon_chess_sdk::{Client, Error, PositionRequest, SearchRequest, DEFAULT_BASE_URL};

fn main() -> Result<(), Error> {
    let url = std::env::var("EPSILON_API_URL").unwrap_or_else(|_| DEFAULT_BASE_URL.into());
    let client = Client::new(url)?;
    // The server keeps no game, so the caller owns the move list.
    let mut game = PositionRequest::new();
    // Ten plies are five moves for each side.
    for _ in 0..10 {
        let best = client.best_move(&SearchRequest::from(game.clone()).depth(2))?;
        match best.uci() {
            // UCI moves are unambiguous, so they can be sent back as they are.
            Some(uci) => game.moves.push(uci.to_string()),
            None => break,
        }
    }
    print!("{}", client.export_pgn(&game)?.pgn);
    Ok(())
}
