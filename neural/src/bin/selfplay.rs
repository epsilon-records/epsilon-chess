use epsilon_neural::policy::{Network, MAX_SIMULATIONS};
use std::{fs::File, io::Write};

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
    Network::read(bytes.as_slice())?;
    File::options()
        .write(true)
        .create_new(true)
        .open(&args[0])?
        .write_all(&bytes)?;
    println!("trained on {completed}/{games} games, next seed {seed}");
    Ok(())
}
