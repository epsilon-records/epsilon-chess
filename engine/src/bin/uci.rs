//! UCI front end: uci, isready, ucinewgame, setoption (ignored), position, go, stop, quit,
//! plus `perft <depth>` and `bench`.

use std::io::{self, BufRead, Write};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{mpsc, Arc};
use std::thread;
use std::time::{Duration, Instant};

use epsilon_engine::procedure::{ProcedureEngine, ProcedureLimits};
use epsilon_engine::search::{mate_in, Limits, Searcher};
use epsilon_engine::{Board, START_FEN};

fn send(line: &str) {
    let mut out = io::stdout().lock();
    let _ = writeln!(out, "{line}");
    let _ = out.flush();
}

fn set_position(tokens: &[&str]) -> Option<Board> {
    Board::from_position_command(&tokens[1..].join(" "))
}

fn value(tokens: &[&str], key: &str) -> Option<u64> {
    tokens.iter().position(|t| *t == key).and_then(|i| tokens.get(i + 1)).and_then(|v| v.parse().ok())
}

/// A share of the clock plus most of the increment, never more than a sixth of what is left.
fn limits(tokens: &[&str], board: &Board) -> Limits {
    let mut l = Limits { max_depth: 64, time: None, nodes: value(tokens, "nodes") };
    if let Some(d) = value(tokens, "depth") {
        l.max_depth = d.max(1) as u32;
    }
    if tokens.contains(&"infinite") {
        return l;
    }
    if let Some(ms) = value(tokens, "movetime") {
        l.time = Some(Duration::from_millis(ms.saturating_sub(20).max(1)));
        return l;
    }
    let (clock, inc) = if board.side == 0 { ("wtime", "winc") } else { ("btime", "binc") };
    if let Some(ms) = value(tokens, clock) {
        let inc = value(tokens, inc).unwrap_or(0) as f64;
        let to_go = value(tokens, "movestogo").unwrap_or(30).max(2) as f64;
        let ms = ms as f64;
        let budget = (ms / to_go + inc * 0.75).min(ms / 6.0).max(5.0);
        l.time = Some(Duration::from_millis(budget as u64));
    }
    l
}

fn score_text(score: i32) -> String {
    match mate_in(score) {
        Some(n) => format!("mate {n}"),
        None => format!("cp {score}"),
    }
}

/// Plays like the app: the seven-step procedure, verified by search. With `go infinite`
/// or `go nodes`, a plain search answers instead (the procedure has no "stop").
fn go(mut board: Board, limits: Limits, stop: Arc<AtomicBool>, own_book: bool) {
    let start = Instant::now();
    if limits.time.is_some() || (limits.nodes.is_none() && limits.max_depth < 64) {
        // decide() can take about twice its budget (a search, then a re-score of the
        // procedure's move), so it gets half.
        let engine = ProcedureEngine::new(ProcedureLimits {
            max_depth: limits.max_depth,
            time: limits.time.map(|t| t / 2),
            mate_moves: 3,
            use_book: own_book,
        });
        match engine.decide(&board) {
            Some(d) => {
                let ms = start.elapsed().as_millis();
                let eval = d.evaluation.clone().unwrap_or_default();
                send(&format!("info string {} {} line {} time {ms}", d.source.label(), eval, d.line));
                send(&format!("bestmove {}", d.mv.uci()));
            }
            None => send("bestmove 0000"),
        }
        return;
    }
    let mut searcher = Searcher::new(&limits);
    searcher.stop = stop;
    let line = searcher.best_line(&mut board, limits.max_depth, |l| {
        let ms = start.elapsed().as_millis().max(1);
        let pv: Vec<String> = l.pv.iter().map(|m| m.uci()).collect();
        send(&format!(
            "info depth {} score {} nodes {} nps {} time {} pv {}",
            l.depth,
            score_text(l.score),
            l.nodes,
            l.nodes as u128 * 1000 / ms,
            ms,
            pv.join(" ")
        ));
    });
    send(&format!("info hashfull {}", searcher.hashfull()));
    match line {
        Some(l) => send(&format!("bestmove {}", l.mv.uci())),
        None => send("bestmove 0000"),
    }
}

const BENCH: [&str; 6] = [
    START_FEN,
    "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1",
    "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1",
    "r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq - 0 1",
    "rnbq1k1r/pp1Pbppp/2p5/8/2B5/8/PPP1NnPP/RNBQK2R w KQ - 1 8",
    "r4rk1/1pp1qppp/p1np1n2/2b1p1B1/2B1P1b1/P1NP1N2/1PP1QPPP/R4RK1 w - - 0 10",
];

fn bench(depth: u32) {
    let start = Instant::now();
    let mut nodes = 0;
    for fen in BENCH {
        let mut b = Board::from_fen(fen).expect("bench position");
        let mut s = Searcher::new(&Limits::depth(depth));
        s.best_line(&mut b, depth, |_| {});
        nodes += s.nodes;
    }
    let ms = start.elapsed().as_millis().max(1);
    send(&format!("bench depth {depth}: {nodes} nodes {} nps {ms} ms", nodes as u128 * 1000 / ms));
}

fn main() {
    let (tx, rx) = mpsc::channel::<String>();
    thread::spawn(move || {
        for line in io::stdin().lock().lines() {
            let Ok(line) = line else { break };
            if tx.send(line).is_err() {
                break;
            }
        }
    });

    let mut board = Board::start();
    let mut own_book = true;
    let mut worker: Option<(thread::JoinHandle<()>, Arc<AtomicBool>)> = None;
    let finish = |worker: &mut Option<(thread::JoinHandle<()>, Arc<AtomicBool>)>, stop: bool| {
        if let Some((handle, flag)) = worker.take() {
            if stop {
                flag.store(true, Ordering::Relaxed);
            }
            let _ = handle.join();
        }
    };

    while let Ok(line) = rx.recv() {
        let tokens: Vec<&str> = line.split_whitespace().collect();
        let Some(&command) = tokens.first() else { continue };
        match command {
            "uci" => {
                send(&format!("id name Epsilon Chess {}", env!("CARGO_PKG_VERSION")));
                send("id author Epsilon Records");
                send("option name OwnBook type check default true");
                send("uciok");
            }
            "isready" => send("readyok"),
            "ucinewgame" => {
                finish(&mut worker, true);
                board = Board::start();
            }
            "position" => {
                finish(&mut worker, true);
                if let Some(b) = set_position(&tokens) {
                    board = b;
                }
            }
            "go" => {
                finish(&mut worker, true);
                if let Some(d) = value(&tokens, "perft") {
                    let start = Instant::now();
                    let n = board.perft(d as u32);
                    send(&format!("perft {d}: {n} nodes in {} ms", start.elapsed().as_millis()));
                    continue;
                }
                let l = limits(&tokens, &board);
                let stop = Arc::new(AtomicBool::new(false));
                let b = board.clone();
                let flag = stop.clone();
                let book = own_book;
                worker = Some((thread::spawn(move || go(b, l, flag, book)), stop));
            }
            "stop" => finish(&mut worker, true),
            "setoption" => {
                // setoption name OwnBook value false
                let text = tokens.join(" ").to_lowercase();
                if text.contains("name ownbook") {
                    own_book = !text.ends_with("value false");
                }
            }
            "bench" => bench(value(&tokens, "bench").map(|d| d as u32).unwrap_or(6)),
            "d" => send(&board.to_fen()),
            "quit" => {
                finish(&mut worker, true);
                return;
            }
            _ => {}
        }
    }
    finish(&mut worker, false);
}
