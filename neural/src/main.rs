//! `epsilon-neural`: a minimal UCI host for the experimental evaluators.
//!
//! UCI is the text protocol between chess programs and their interfaces. This host supports the
//! commands that a comparison match needs, with a single best line. The `EpsilonEvaluator`
//! option selects the classical engine (default), the built-in pilot network (`Neural`), or a
//! policy/value checkpoint loaded with `PolicyFile` (`PolicyValue`).
//!
//! The main thread reads commands while a worker thread searches, so that `stop` works.
//! Changing the position or an option first ends the running search. An evaluator that cannot
//! be loaded falls back to another, with an `info string` that says so.

use epsilon_engine::{
    eval,
    search::{mate_in, SearchControl},
    Board, Limits,
};
use epsilon_neural::policy::Network;
use epsilon_neural::{neural_mate_in, search, Model, MAX_DEPTH};
use std::{
    io::{self, BufRead},
    sync::{atomic::Ordering, Arc},
    thread,
    time::Duration,
};

/// Formats a score for `info`. The two searches encode mate differently, so the caller says
/// which one produced it.
fn score_text(score: i32, neural: bool) -> String {
    let distance = if neural {
        neural_mate_in(score)
    } else {
        mate_in(score)
    };
    match distance {
        Some(moves) => format!("mate {moves}"),
        None => format!("cp {score}"),
    }
}

/// The running search, if any: its stop control and thread.
#[derive(Default)]
struct Worker(Option<(Arc<SearchControl>, thread::JoinHandle<()>)>);
impl Worker {
    /// Waits for the search to end, after telling it to stop if `stop` is set. Does nothing if
    /// none is running.
    ///
    /// # Panics
    ///
    /// Panics if the search thread panicked.
    fn finish(&mut self, stop: bool) {
        if let Some((control, handle)) = self.0.take() {
            if stop {
                // A relaxed store is enough: the flag carries no other data, and `join`
                // synchronises the rest.
                control.stop.store(true, Ordering::Relaxed);
            }
            handle.join().unwrap();
        }
    }
}

/// Command loop. Unknown or malformed commands are ignored, as UCI asks.
fn main() {
    let mut board = Board::start();
    let mut model: Option<Arc<Model>> = None;
    let mut policy: Option<Arc<Network>> = None;
    // Whether `PolicyValue` was chosen. It takes effect only while a checkpoint is loaded, so
    // the two options may come in either order.
    let mut selected = false;
    let mut worker = Worker::default();
    for line in io::stdin().lock().lines().map_while(Result::ok) {
        let words: Vec<_> = line.split_whitespace().collect();
        match words.as_slice() {
            ["uci"] => {
                println!("id name Epsilon Neural host v1");
                println!("option name EpsilonEvaluator type combo default Classical var Classical var Neural var PolicyValue");
                println!("option name PolicyFile type string default <empty>");
                println!("uciok");
            }
            ["isready"] => println!("readyok"),
            ["setoption", "name", name, "value", path @ ..]
                if name.eq_ignore_ascii_case("PolicyFile") =>
            {
                worker.finish(true);
                // Keep spaces inside the file name exactly as sent by the interface.
                // `split_whitespace` returned slices of `line`, so the address difference is
                // the offset of the first word.
                let raw = path.first().map_or("", |first| {
                    let start = first.as_ptr() as usize - line.as_ptr() as usize;
                    line[start..].trim_end()
                });
                policy = std::fs::File::open(raw)
                    .and_then(Network::read)
                    .ok()
                    .map(Arc::new);
                if policy.is_none() {
                    println!(
                        "info string invalid PolicyFile, using {}",
                        if model.is_some() {
                            "Neural v1"
                        } else {
                            "Classical"
                        }
                    );
                }
            }
            ["setoption", "name", name, "value", value]
                if name.eq_ignore_ascii_case("EpsilonEvaluator") =>
            {
                worker.finish(true);
                // Any unknown value selects the classical engine.
                selected = value.eq_ignore_ascii_case("PolicyValue");
                model = if value.eq_ignore_ascii_case("neural") {
                    Model::load(include_bytes!("../../training/pilot-v1/model.bin")).map(Arc::new)
                } else {
                    None
                };
                println!(
                    "info string EpsilonEvaluator {}",
                    if selected && policy.is_some() {
                        "PolicyValue"
                    } else if model.is_some() {
                        "Neural v1"
                    } else {
                        "Classical"
                    }
                );
            }
            ["eval"] if selected && policy.is_some() => println!(
                "info string PolicyValue side-to-move cp {}",
                policy.as_ref().unwrap().score(&board)
            ),
            ["eval"] => match &model {
                Some(m) => println!("info string Neural v1 side-to-move cp {}", m.score(&board)),
                None => println!(
                    "info string Classical side-to-move cp {}",
                    eval::evaluate(&board)
                ),
            },
            // A refused position is reported, and the previous one stays.
            ["position", rest @ ..] => {
                worker.finish(true);
                match Board::parse_position_command(&rest.join(" ")) {
                    Ok(b) => board = b,
                    Err(reason) => println!("info string position refused: {reason}"),
                }
            }
            ["go", rest @ ..] => {
                worker.finish(true);
                let mut b = board.clone();
                let m = model.clone();
                // The number after a keyword, if present and valid.
                let value = |key: &str| {
                    rest.windows(2)
                        .find(|a| a[0] == key)
                        .and_then(|a| a[1].parse::<u64>().ok())
                };
                // Without an exact move time, spend a fortieth of the clock. Increments are
                // ignored.
                let clock = if board.side == 0 { "wtime" } else { "btime" };
                let ms = value("movetime").or_else(|| value(clock).map(|t| t / 40));
                // With a time limit or `infinite`, let that decide and search as deep as
                // possible. A bare `go` gets a small fixed depth.
                let depth = value("depth")
                    .unwrap_or(if ms.is_some() || rest.contains(&"infinite") {
                        u64::from(MAX_DEPTH)
                    } else {
                        4
                    })
                    .clamp(1, u64::from(MAX_DEPTH));
                let mut limits = Limits::depth(depth as u32);
                limits.time = ms.map(|n| Duration::from_millis(n.max(1)));
                let net = policy.clone().filter(|_| selected);
                // Simulations of the policy search, chosen in the same way.
                let budget = value("nodes")
                    .unwrap_or(if ms.is_some() || rest.contains(&"infinite") {
                        8192
                    } else {
                        128
                    })
                    .clamp(1, 8192) as u32;
                // Creating the control starts the clock, before the thread is spawned.
                let control = SearchControl::new(&limits);
                let c = control.clone();
                let handle = thread::Builder::new()
                    // Both searches recurse up to `MAX_DEPTH` levels, so reserve 8 MiB instead
                    // of relying on the platform's default.
                    .stack_size(8 << 20)
                    .spawn(move || {
                        if let Some(net) = net {
                            let visits = net.search(&mut b, budget, || {
                                c.stop.load(Ordering::Relaxed)
                                    || limits.time.is_some_and(|t| c.elapsed() >= t)
                            });
                            let best = visits.iter().max_by_key(|v| v.1);
                            if let Some((mv, _)) = best {
                                println!(
                                    "info nodes {} time {} pv {}",
                                    visits.iter().map(|v| v.1).sum::<u32>(),
                                    c.elapsed_ms(),
                                    mv.uci()
                                );
                            }
                            println!(
                                "bestmove {}",
                                // `0000` is the UCI null move, sent when there is no legal
                                // move.
                                best.map_or_else(|| "0000".to_owned(), |v| v.0.uci())
                            );
                            return;
                        }
                        let best = search(&mut b, m.as_deref(), &limits, c.clone(), |l| {
                            // At least 1 ms, to avoid dividing by zero in the speed below.
                            let ms = c.elapsed_ms().max(1);
                            let pv = l.pv.iter().map(|m| m.uci()).collect::<Vec<_>>().join(" ");
                            println!(
                                "info depth {} score {} nodes {} time {} nps {} pv {}",
                                l.depth,
                                score_text(l.score, m.is_some()),
                                l.nodes,
                                ms,
                                l.nodes * 1000 / ms,
                                pv
                            );
                        });
                        println!(
                            "bestmove {}",
                            best.map_or_else(|| "0000".to_owned(), |m| m.uci())
                        );
                    })
                    .unwrap();
                worker.0 = Some((control, handle));
            }
            ["stop"] | ["ucinewgame"] => worker.finish(true),
            ["quit"] => {
                worker.finish(true);
                return;
            }
            _ => {}
        }
    }
    // End of input without `quit`: let a running search finish, so that piped commands still
    // get their `bestmove`.
    worker.finish(false);
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Each score scale switches from centipawns to mate exactly at its own limit, with the
    /// right sign.
    #[test]
    fn mate_boundaries_are_specific_to_the_active_search() {
        for sign in [-1, 1] {
            for cp in [0, 1, 500, 29_935] {
                for neural in [true, false] {
                    assert_eq!(score_text(sign * cp, neural), format!("cp {}", sign * cp));
                }
            }
            // 64 plies from mate, the deepest that the neural search can report.
            assert_eq!(
                score_text(sign * 29_936, true),
                format!("mate {}", sign * 32)
            );
            assert_eq!(
                score_text(sign * 29_999, false),
                format!("cp {}", sign * 29_999)
            );
            let threshold = epsilon_engine::search::MATE_THRESHOLD;
            let cp = sign * (threshold - 1);
            assert_eq!(score_text(cp, false), format!("cp {cp}"));
            assert_eq!(
                score_text(sign * threshold, false),
                format!("mate {}", sign * 500)
            );
        }
    }
}
