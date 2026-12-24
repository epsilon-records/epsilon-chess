//! `selfplay`: trains a policy/value network on games against itself.
//!
//! Usage: `selfplay OUTPUT SEED GAMES SIMULATIONS [INPUT]`. With INPUT it continues from that
//! checkpoint, otherwise it starts from a new network. The last line prints the next seed:
//! passing it with the checkpoint continues exactly as an uninterrupted run would.

use epsilon_neural::policy::{Network, MAX_SIMULATIONS};
use std::{fs::File, io::Write};

/// Checks the arguments, plays and learns game by game, then writes the checkpoint.
///
/// # Errors
///
/// Fails on wrong arguments, an unreadable input, an existing output file, or if no game was
/// completed.
fn main() -> Result<(), Box<dyn std::error::Error>> {
    let args: Vec<_> = std::env::args().skip(1).collect();
    if !(4..=5).contains(&args.len()) {
        return Err("usage: selfplay OUTPUT SEED GAMES SIMULATIONS [INPUT]".into());
    }
    let mut seed = args[1].parse::<u64>()?;
    let games = args[2].parse::<u32>()?;
    let budget = args[3].parse::<u32>()?;
    if !(1..=1000).contains(&games) || !(1..=MAX_SIMULATIONS).contains(&budget) {
        return Err("expected 1..1000 games and 1..8192 simulations".into());
    }
    let mut net = if let Some(path) = args.get(4) {
        Network::read(File::open(path)?)?
    } else {
        Network::new(seed)
    };
    let mut completed = 0;
    for game in 1..=games {
        if let Some(score) = net.train_game(&mut seed, budget) {
            completed += 1;
            println!("game {game} white {score}");
        } else {
            println!("game {game} discarded");
        }
    }
    if completed == 0 {
        return Err("no completed games".into());
    }
    let bytes = net.encode();
    // Read the result back before writing. This refuses weights that have grown out of the
    // valid range.
    Network::read(bytes.as_slice())?;
    File::options()
        .write(true)
        // Never overwrite an earlier checkpoint.
        .create_new(true)
        .open(&args[0])?
        .write_all(&bytes)?;
    println!("trained on {completed}/{games} games, next seed {seed}");
    Ok(())
}
