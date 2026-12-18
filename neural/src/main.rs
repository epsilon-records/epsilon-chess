//! Minimal single-PV UCI host for the experimental package.
use epsilon_engine::{eval, search::SearchControl, Board, Limits};
use epsilon_neural::{search, Model};
use std::{
    io::{self, BufRead},
    sync::{atomic::Ordering, Arc},
    thread,
    time::Duration,
};

#[derive(Default)]
struct Worker(Option<(Arc<SearchControl>, thread::JoinHandle<()>)>);
impl Worker {
    fn finish(&mut self, stop: bool) {
        if let Some((control, handle)) = self.0.take() {
            if stop {
                control.stop.store(true, Ordering::Relaxed);
            }
            handle.join().unwrap();
        }
    }
}

fn main() {
    let mut board = Board::start();
    let mut model: Option<Arc<Model>> = None;
    let mut worker = Worker::default();
    for line in io::stdin().lock().lines().map_while(Result::ok) {
        let words: Vec<_> = line.split_whitespace().collect();
        match words.as_slice() {
            ["uci"] => {
                println!("id name Epsilon Neural host v1");
                println!("option name EpsilonEvaluator type combo default Classical var Classical var Neural");
                println!("uciok");
            }
            ["isready"] => println!("readyok"),
            ["setoption", "name", name, "value", value]
                if name.eq_ignore_ascii_case("EpsilonEvaluator") =>
            {
                worker.finish(true);
                model = if value.eq_ignore_ascii_case("neural") {
                    Model::load(include_bytes!("../../training/pilot-v1/model.bin")).map(Arc::new)
                } else {
                    None
                };
                println!(
                    "info string EpsilonEvaluator {}",
                    if model.is_some() {
                        "Neural v1"
                    } else {
                        "Classical"
                    }
                );
            }
            ["eval"] => match &model {
                Some(m) => println!("info string Neural v1 side-to-move cp {}", m.score(&board)),
                None => println!(
                    "info string Classical side-to-move cp {}",
                    eval::evaluate(&board)
                ),
            },
            ["position", rest @ ..] => {
                worker.finish(true);
                if let Some(b) = Board::from_position_command(&rest.join(" ")) {
                    board = b;
                }
            }
            ["go", rest @ ..] => {
                worker.finish(true);
                let mut b = board.clone();
                let m = model.clone();
                let value = |key: &str| {
                    rest.windows(2)
                        .find(|a| a[0] == key)
                        .and_then(|a| a[1].parse::<u64>().ok())
                };
                let clock = if board.side == 0 { "wtime" } else { "btime" };
                let ms = value("movetime").or_else(|| value(clock).map(|t| t / 40));
                let depth = value("depth")
                    .unwrap_or(if ms.is_some() || rest.contains(&"infinite") {
                        64
                    } else {
                        4
                    })
                    .clamp(1, 64);
                let mut limits = Limits::depth(depth as u32);
                limits.time = ms.map(|n| Duration::from_millis(n.max(1)));
                let control = SearchControl::new(&limits);
                let c = control.clone();
                let handle = thread::Builder::new()
                    .stack_size(8 << 20)
                    .spawn(move || {
                        let best = search(&mut b, m.as_deref(), &limits, c.clone(), |l| {
                            let ms = c.elapsed_ms().max(1);
                            let pv = l.pv.iter().map(|m| m.uci()).collect::<Vec<_>>().join(" ");
                            println!(
                                "info depth {} score cp {} nodes {} time {} nps {} pv {}",
                                l.depth,
                                l.score,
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
    worker.finish(false);
}
