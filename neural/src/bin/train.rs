//! `train`: creates the v1 pilot network from games of the classical engine against itself.
//!
//! Usage: `train DIRECTORY SEED ATTEMPTS`. It plays bounded games on one thread, labels every
//! position with the result of its game, fits the network, and measures it on held-out games.
//! The directory receives `games.tsv` and `model.bin`; a JSON summary goes to standard output.
//! The same arguments give the same data and network.
//!
//! This is a research tool, so invalid arguments and failed writes simply panic.

use epsilon_engine::{
    search::{SearchControl, TranspositionTable},
    Board, Game, Limits, Searcher, START_FEN,
};
use epsilon_neural::{Features, Model, VERSION};
use std::{collections::BTreeMap, fs, io::Write, path::PathBuf, sync::Arc};

/// Longest game in plies. Undecided games are left out.
const CAP: usize = 512;
/// Number of cache entries.
const SLOTS: usize = 4096;
/// Passes over the training data.
const EPOCHS: usize = 8;
/// Search depth of the players in plies.
const DEPTH: u32 = 2;

/// Everything that determines the features of a position: version, pieces, side, castling
/// rights and raw en passant square.
///
/// The hash only selects a slot, so a full comparison is needed to rule out collisions. Clocks
/// and repetition history affect the game result, never the features.
#[derive(PartialEq, Eq)]
struct Key(u8, [u64; 12], usize, u8, i8);

/// Remembers extracted features. Each position has one possible slot, and a newer one replaces
/// the older.
struct Cache {
    /// Entries by hash modulo [`SLOTS`].
    slots: Vec<Option<(Key, Features)>>,
    /// Requests answered from the cache, for the summary.
    hits: usize,
    /// All requests, for the summary.
    requests: usize,
}

impl Cache {
    /// Creates an empty cache.
    fn new() -> Self {
        Self {
            slots: (0..SLOTS).map(|_| None).collect(),
            hits: 0,
            requests: 0,
        }
    }
    /// Returns the features of a position, extracting them only if they are not cached.
    fn get(&mut self, b: &Board) -> Features {
        self.requests += 1;
        let key = Key(VERSION, b.pieces, b.side, b.castling, b.en_passant);
        let slot = &mut self.slots[b.hash as usize % SLOTS];
        if let Some((old, f)) = slot {
            if *old == key {
                self.hits += 1;
                return *f;
            }
        }
        let f = Features::extract(b);
        *slot = Some((key, f));
        f
    }
}

/// For each distinct position, the number of games White won, drew and lost from it. A position
/// that repeats within a game counts each time. The map is ordered, so training visits
/// positions in a reproducible order.
type Data = BTreeMap<Features, [usize; 3]>;
/// Total occurrences, counting repeats.
fn count(data: &Data) -> usize {
    data.values().flatten().sum()
}

/// Mean logistic loss per occurrence; lower is better. Always predicting one half gives ln 2,
/// about 0.693.
fn loss(model: &Model, data: &Data) -> f64 {
    let mut total = 0.;
    for (f, &[w, d, l]) in data {
        // Keep away from 0 and 1, where the logarithm is infinite.
        let p = (model.predict(f) as f64).clamp(1e-12, 1. - 1e-12);
        // A draw counts as half a win and half a loss.
        total -= (w as f64 + d as f64 * 0.5) * p.ln() + (l as f64 + d as f64 * 0.5) * (1. - p).ln();
    }
    total / count(data) as f64
}

/// Trains a new network on the data.
fn fit(seed: u64, data: &Data) -> Model {
    let mut model = Model::initial(seed);
    for _ in 0..EPOCHS {
        for (f, &[w, d, l]) in data {
            let n = w + d + l;
            // The average result is the best single target for the position. Repeating the step
            // gives frequent positions their weight.
            let target = (w as f32 + 0.5 * d as f32) / n as f32;
            for _ in 0..n {
                model.update(f, target, 0.01);
            }
        }
    }
    model
}

/// Creates a classical player with its own 1 MiB table, so that the two sides share no
/// information.
fn player() -> Searcher {
    Searcher::with_table(
        Arc::new(TranspositionTable::new(1)),
        SearchControl::new(&Limits::depth(DEPTH)),
    )
}

/// Plays the games, splits the data, trains, verifies the saved model and prints the summary.
fn main() {
    let mut args = std::env::args().skip(1);
    let dir = PathBuf::from(args.next().expect("output directory"));
    let seed: u64 = args.next().expect("seed").parse().unwrap();
    let attempts: usize = args.next().expect("attempts").parse().unwrap();
    assert!((5..=1000).contains(&attempts));
    fs::create_dir_all(&dir).unwrap();
    let mut games = fs::File::create(dir.join("games.tsv")).unwrap();
    writeln!(games, "attempt\tsplit\ttermination\tresult\tmoves").unwrap();
    let mut rng = seed;
    // A random number below `n`, from the same generator as the network's initial weights.
    let mut choose = |n: usize| {
        rng = rng.wrapping_mul(6364136223846793005).wrapping_add(1);
        (rng >> 32) as usize % n
    };
    // Shuffle the 20 first moves (Fisher-Yates). They define the groups for the split below.
    let mut starts = Board::start().legal_moves();
    for i in (1..starts.len()).rev() {
        starts.swap(i, choose(i + 1));
    }
    let mut cache = Cache::new();
    let mut train = Data::new();
    let mut test = Data::new();
    let mut completed = [0; 2];
    let mut outcomes = [0; 3];
    for id in 0..attempts {
        // Split by first move, not by position: positions of one game are too similar to judge
        // a network trained on the others. Every fifth group is held out.
        let group = id % starts.len();
        let held = group.is_multiple_of(5);
        let mut game = Game::new(START_FEN).unwrap();
        assert!(game.play(starts[group]));
        // Three more random plies make the games differ; the engine itself is deterministic.
        for _ in 1..4 {
            let moves = game.current_mut().legal_moves();
            assert!(game.play(moves[choose(moves.len())]));
        }
        let mut players = [player(), player()];
        let mut positions = Vec::new();
        // Recording starts after the random opening. Each position is stored before the engine
        // moves.
        while game.moves.len() < CAP && game.result().is_none() {
            positions.push(cache.get(game.current()));
            let s = &mut players[game.current().side];
            s.reset(SearchControl::new(&Limits::depth(DEPTH)));
            let line = s.best_line(game.current_mut(), DEPTH, |_| {}).unwrap();
            assert!(game.play(line.mv));
            // The rules engine ends a game at once only for automatic draws. Claim threefold
            // repetition and the fifty-move rule whenever possible, which keeps the pilot's
            // original policy.
            game.claim_draw(None);
        }
        // Without a result there is no label, so skip games that reached the cap.
        let Some(result) = game.result() else {
            continue;
        };
        // Index into `Data` counts: White wins, draw, Black wins.
        let outcome = match result.winner() {
            Some(0) => 0,
            None => 1,
            _ => 2,
        };
        completed[held as usize] += 1;
        outcomes[outcome] += 1;
        let data = if held { &mut test } else { &mut train };
        for f in positions {
            data.entry(f).or_default()[outcome] += 1;
        }
        let moves = game
            .moves
            .iter()
            .map(|m| m.uci())
            .collect::<Vec<_>>()
            .join(" ");
        writeln!(
            games,
            "{id}\t{}\t{}\t{}\t{moves}",
            if held { "held" } else { "train" },
            result.key(),
            ["1-0", "1/2-1/2", "0-1"][outcome]
        )
        .unwrap();
    }
    let before = count(&train);
    // Different first moves can reach the same position. Remove shared ones from training, so
    // that the held-out loss measures only unseen positions.
    train.retain(|f, _| !test.contains_key(f));
    assert!(!train.is_empty() && !test.is_empty() && train.keys().all(|f| !test.contains_key(f)));
    let model = fit(seed, &train);
    let path = dir.join("model.bin");
    fs::write(&path, model.encode()).unwrap();
    // Judge the file as saved, not the network in memory.
    let loaded = Arc::new(Model::load(&fs::read(path).unwrap()).unwrap());
    // Check that the network can play at all.
    let mut board = Board::start();
    let control = SearchControl::new(&Limits::depth(DEPTH));
    let mv = epsilon_neural::search(
        &mut board,
        Some(loaded.as_ref()),
        &Limits::depth(DEPTH),
        control,
        |_| {},
    )
    .unwrap();
    assert!(board.legal_moves().contains(&mv));
    println!(
        r#"{{
        "version": {VERSION}, "seed": {seed}, "attempts": {attempts}, "ply_cap": {CAP},
        "source": "classical Epsilon vs Epsilon, independent single-thread 1 MiB tables, four seeded legal opening plies, terminal Game results",
        "depth": {DEPTH}, "epochs": {EPOCHS}, "games_train_held": {completed:?}, "games_white_draw_black": {outcomes:?},
        "positions_train": {}, "positions_held": {}, "unique_train": {}, "unique_held": {},
        "split": "shuffled first move, every fifth group held out", "train_occurrences_removed": {}, "remaining_overlap": 0,
        "cache_slots": {SLOTS}, "cache_requests": {}, "cache_hits": {},
        "held_log_loss": {}, "constant_half_log_loss": {}, "legal_neural_start_move": "{}"
    }}"#,
        count(&train),
        count(&test),
        train.len(),
        test.len(),
        before - count(&train),
        cache.requests,
        cache.hits,
        loss(&loaded, &test),
        std::f64::consts::LN_2,
        mv.uci()
    );
}

#[cfg(test)]
mod tests {
    use super::*;
    /// A cache entry is reused only if the version and every input match, even when the hashes
    /// collide.
    #[test]
    fn exact_cache_and_version() {
        let mut cache = Cache::new();
        let mut b = Board::start();
        let start = cache.get(&b);
        assert_eq!(cache.get(&b), start);
        // Pretend that the entry came from another version.
        cache.slots[b.hash as usize % SLOTS].as_mut().unwrap().0 .0 = 0;
        assert_eq!(cache.get(&b), start);
        // Force hash collisions while changing one input at a time.
        // The fields are changed directly, so `hash` stays the same and every request goes to
        // the same slot.
        b.side = 1;
        assert_ne!(cache.get(&b), start);
        b.castling = 0;
        assert_eq!(cache.get(&b), Features::extract(&b));
        b.en_passant = 20;
        assert_eq!(cache.get(&b), Features::extract(&b));
        b.pieces[0] = 0;
        assert_eq!(cache.get(&b), Features::extract(&b));
        assert_eq!(cache.hits, 1);
    }
    /// Positions are counted with repeats, and fitting is reproducible.
    #[test]
    fn counts_and_deterministic_fit() {
        let f = Features::extract(&Board::start());
        let data = Data::from([(f, [4, 1, 1])]);
        assert_eq!(count(&data), 6);
        let m = fit(19, &data);
        assert!(m.predict(&f) > 0.5);
        assert_eq!(m.encode(), fit(19, &data).encode());
    }
}
