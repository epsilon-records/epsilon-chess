//! UCI front end: the `epsilon-engine` binary.
//!
//! UCI (Universal Chess Interface) is the text protocol by which chess programs drive an engine
//! over standard input and output. The engine keeps no game state beyond the last `position`
//! command.
//!
//! Standard commands: uci, isready, ucinewgame, setoption, position, go (wtime btime winc binc
//! movestogo depth nodes mate movetime infinite ponder searchmoves), stop, ponderhit, quit.
//! Developer commands, as in Stockfish: bench, speedtest, perft, go perft, d, eval, evaljson,
//! flip, compiler, audit, export_net.
//!
//! With other command-line arguments the binary is an ordinary command-line tool; see `cli`.
//!
//! # Threads
//!
//! * A reader thread forwards lines from standard input through a channel, so that `stop` and
//!   `quit` arrive while the engine is thinking.
//! * The main thread interprets commands and never searches, apart from the blocking developer
//!   commands.
//! * A worker thread runs each `go` and prints its `bestmove`. At most one worker exists. Any
//!   command that changes the position or the table stops and joins it first.

mod cli;

use std::fs::{File, OpenOptions};
use std::io::{self, BufRead, Write};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{mpsc, Arc, Mutex, OnceLock};
use std::thread;
use std::time::{Duration, Instant};

use epsilon_engine::book;
use epsilon_engine::eval;
use epsilon_engine::search::{
    mate_in, search_threads, Limits, RootOptions, SearchControl, SearchInfo, SearchLine, Searcher,
    TranspositionTable,
};
use epsilon_engine::strength::{self, Skill};
use epsilon_engine::types::Move;
use epsilon_engine::{Board, START_FEN};

// MARK: Output and the debug log

/// The debug log, `None` while logging is off. Global because every line sent or received goes
/// through it, from any thread.
fn log_file() -> &'static Mutex<Option<File>> {
    static LOG: OnceLock<Mutex<Option<File>>> = OnceLock::new();
    LOG.get_or_init(|| Mutex::new(None))
}

/// Writes a line to the debug log if it is open. Logging failures never disturb the engine.
fn log(prefix: &str, line: &str) {
    if let Ok(mut guard) = log_file().lock() {
        if let Some(f) = guard.as_mut() {
            let _ = writeln!(f, "{prefix} {line}");
        }
    }
}

/// Prints one line and flushes it at once, because a GUI waits for each answer. Write errors
/// are ignored: they mean the GUI has gone away.
fn send(line: &str) {
    log("<<", line);
    let mut out = io::stdout().lock();
    let _ = writeln!(out, "{line}");
    let _ = out.flush();
}

/// Reports the root move being searched and its number, counted from 1.
fn report_currmove(m: Move, n: usize) {
    send(&format!("info currmove {} currmovenumber {n}", m.uci()));
}

// MARK: Options

/// The engine options that `setoption` changes.
#[derive(Clone)]
struct Options {
    /// Size of the transposition table in MB.
    hash_mb: usize,
    /// Search threads.
    threads: usize,
    /// Number of best lines to report.
    multipv: usize,
    /// Whether to suggest a move to ponder on.
    ponder: bool,
    /// Whether to play from the built-in opening book.
    own_book: bool,
    /// Milliseconds kept back for each move to cover communication delays.
    move_overhead: u64,
    /// Nodes per millisecond, to replace the clock with a node count; 0 means off.
    nodestime: u64,
    /// Skill level from 0 to 20.
    skill: u32,
    /// Use `elo` instead of `skill`.
    limit_strength: bool,
    /// Target rating for `limit_strength`.
    elo: u32,
    /// Whether to add win, draw and loss estimates to the output.
    show_wdl: bool,
}

impl Default for Options {
    fn default() -> Self {
        Options {
            hash_mb: TranspositionTable::DEFAULT_MB,
            threads: 1,
            multipv: 1,
            ponder: false,
            own_book: true,
            move_overhead: 10,
            nodestime: 0,
            skill: strength::MAX_SKILL,
            limit_strength: false,
            elo: strength::MAX_ELO,
            show_wdl: false,
        }
    }
}

impl Options {
    /// The effective skill. A target rating overrides the skill level.
    fn skill(&self) -> Skill {
        if self.limit_strength {
            Skill::from_elo(self.elo)
        } else {
            Skill { level: self.skill }
        }
    }
}

/// Announces the options with their types, defaults and ranges, as the `uci` command requires.
fn print_options() {
    let o = Options::default();
    send("option name Debug Log File type string default <empty>");
    send("option name NumaPolicy type string default auto");
    send("option name Threads type spin default 1 min 1 max 256");
    send(&format!(
        "option name Hash type spin default {} min 1 max 65536",
        o.hash_mb
    ));
    send("option name Clear Hash type button");
    send("option name Ponder type check default false");
    send("option name MultiPV type spin default 1 min 1 max 256");
    send(&format!(
        "option name Skill Level type spin default {} min 0 max {}",
        strength::MAX_SKILL,
        strength::MAX_SKILL
    ));
    send(&format!(
        "option name Move Overhead type spin default {} min 0 max 5000",
        o.move_overhead
    ));
    send("option name nodestime type spin default 0 min 0 max 10000");
    send("option name UCI_LimitStrength type check default false");
    send(&format!(
        "option name UCI_Elo type spin default {} min {} max {}",
        strength::MAX_ELO,
        strength::MIN_ELO,
        strength::MAX_ELO
    ));
    send("option name UCI_ShowWDL type check default false");
    send("option name OwnBook type check default true");
}

// MARK: Go

/// A parsed `go` command.
struct Go {
    /// Depth and node limits.
    limits: Limits,
    /// (soft, hard) time limits. The search aims for the soft one and never exceeds the hard
    /// one.
    times: Option<(Duration, Duration)>,
    /// Search until `stop`.
    infinite: bool,
    /// Think on the opponent's time until `ponderhit` or `stop`.
    ponder: bool,
    /// Look for a mate in this many moves.
    mate: Option<u32>,
    /// Consider only these root moves; empty means all.
    searchmoves: Vec<Move>,
}

/// Words that end a `searchmoves` list.
const GO_KEYWORDS: [&str; 13] = [
    "wtime",
    "btime",
    "winc",
    "binc",
    "movestogo",
    "depth",
    "nodes",
    "mate",
    "movetime",
    "infinite",
    "ponder",
    "searchmoves",
    "perft",
];

/// The number that follows `key`, if present and valid.
fn value(tokens: &[&str], key: &str) -> Option<u64> {
    tokens
        .iter()
        .position(|t| *t == key)
        .and_then(|i| tokens.get(i + 1))
        .and_then(|v| v.parse().ok())
}

/// Parses `go` and does the time management: an optimum share of the clock (soft limit,
/// adjusted by the search for stability) and a maximum (hard limit), after the move overhead.
fn parse_go(tokens: &[&str], board: &mut Board, o: &Options) -> Go {
    let mut g = Go {
        limits: Limits {
            max_depth: 64,
            time: None,
            nodes: value(tokens, "nodes"),
        },
        times: None,
        infinite: tokens.contains(&"infinite"),
        ponder: tokens.contains(&"ponder"),
        mate: value(tokens, "mate").map(|m| m as u32),
        searchmoves: Vec::new(),
    };
    if let Some(i) = tokens.iter().position(|t| *t == "searchmoves") {
        for t in &tokens[i + 1..] {
            if GO_KEYWORDS.contains(t) {
                break;
            }
            if let Some(m) = board.parse_uci(t) {
                g.searchmoves.push(m);
            }
        }
    }
    if let Some(d) = value(tokens, "depth") {
        g.limits.max_depth = d.clamp(1, 120) as u32;
    }
    // SearchControl snapshots the node limit before the worker starts.
    let skill = o.skill();
    g.limits.max_depth = g.limits.max_depth.min(skill.max_depth());
    if let Some(cap) = skill.max_nodes() {
        g.limits.nodes = Some(g.limits.nodes.map_or(cap, |n| n.min(cap)));
    }
    if let Some(ms) = value(tokens, "movetime") {
        // Exactly this long, so both limits are the same.
        let t = Duration::from_millis(ms.saturating_sub(o.move_overhead).max(1));
        g.times = Some((t, t));
        return g;
    }
    let (clock, inc) = if board.side == 0 {
        ("wtime", "winc")
    } else {
        ("btime", "binc")
    };
    if let Some(ms) = value(tokens, clock) {
        let inc = value(tokens, inc).unwrap_or(0) as f64;
        let left = (ms.saturating_sub(o.move_overhead)).max(1) as f64;
        // Without a stated number of moves, plan for 50 minus half the moves played, but at
        // least 25.
        let to_go = value(tokens, "movestogo")
            .map(|m| m.clamp(1, 50) as f64)
            .unwrap_or_else(|| (50.0 - board.fullmove as f64 / 2.0).max(25.0));
        // An even share of the clock plus most of the increment, but at most a fifth of what is
        // left.
        let optimum = (left / to_go + inc * 0.8).min(left * 0.2).max(1.0);
        // A difficult move may take 4.5 times as long, within 40 percent of the clock. If this
        // is the last move before new time is added, it may use 85 percent.
        let maximum = (optimum * 4.5)
            .min(left * if to_go <= 1.0 { 0.85 } else { 0.4 })
            .max(optimum);
        if o.nodestime > 0 {
            // Count nodes instead of milliseconds (for reproducible tests).
            let budget = (optimum * o.nodestime as f64) as u64;
            g.limits.nodes = Some(g.limits.nodes.map_or(budget, |n| n.min(budget)));
        } else {
            g.times = Some((
                Duration::from_millis(optimum as u64),
                Duration::from_millis(maximum as u64),
            ));
        }
    }
    g
}

/// A score in UCI form. Mates are given in moves, negative when the engine is being mated.
fn score_text(score: i32) -> String {
    match mate_in(score) {
        Some(n) => format!("mate {n}"),
        None => format!("cp {score}"),
    }
}

/// One UCI `info` line. `wdl` is (win, draw, loss) in permille.
fn info_line(i: &SearchInfo, wdl: Option<(u32, u32, u32)>) -> String {
    // At least 1 ms, to avoid dividing by zero.
    let ms = i.time.as_millis().max(1);
    let pv: Vec<String> = i.pv.iter().map(|m| m.uci()).collect();
    let bound = match i.bound {
        Some(true) => " lowerbound",
        Some(false) => " upperbound",
        None => "",
    };
    let wdl = wdl
        .map(|(w, d, l)| format!(" wdl {w} {d} {l}"))
        .unwrap_or_default();
    format!(
        "info depth {} seldepth {} multipv {} score {}{bound}{wdl} nodes {} nps {} hashfull {} tbhits {} time {} pv {}",
        i.depth,
        i.seldepth.max(i.depth),
        i.multipv,
        score_text(i.score),
        i.nodes,
        i.nodes as u128 * 1000 / ms,
        i.hashfull,
        i.tb_hits,
        ms,
        pv.join(" ")
    )
}

/// A random-looking number from the clock, good enough to vary play at reduced strength.
fn random() -> u64 {
    let t = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_nanos() as u64)
        .unwrap_or(1);
    t.wrapping_mul(0x9E37_79B9_7F4A_7C15) ^ (t >> 31)
}

/// Searches and answers with `bestmove`. Runs on its own thread so "stop" and "ponderhit" are
/// read.
///
/// `halt` is separate from the control's stop flag: the search sets the latter itself when a
/// limit is reached, while `halt` only ever means that the GUI wants the answer now.
fn go(
    mut board: Board,
    g: Go,
    o: Options,
    tt: Arc<TranspositionTable>,
    control: Arc<SearchControl>,
    halt: Arc<AtomicBool>,
) {
    // Book first, unless the GUI restricted the moves or asked for analysis.
    if o.own_book && g.searchmoves.is_empty() && !g.infinite && !g.ponder && g.mate.is_none() {
        if let Some(m) = book::book_move(&mut board, 0) {
            let name = book::opening_name(&board.clone().after(m).repetition_key())
                .map(|(eco, n)| format!(" ({eco} {n})"))
                .unwrap_or_default();
            send(&format!("info string book move{name}"));
            send(&format!("bestmove {}", m.uci()));
            return;
        }
    }
    let skill = o.skill();
    // Start the clock settings only now, so that a book lookup does not count.
    if let Some((soft, hard)) = g.times {
        control.set_times(Some(soft), Some(hard));
    }
    let opts = RootOptions {
        // Reduced strength needs several lines to choose from, even if the GUI asked for one.
        multipv: o.multipv.max(skill.multipv()),
        searchmoves: g.searchmoves.clone(),
        mate: g.mate,
        thread: 0,
    };
    let material = board.non_pawn_material();
    let show_wdl = o.show_wdl;
    // Only this many lines were requested, so hide the extra ones.
    let shown = o.multipv;
    let lines: Vec<SearchLine> = search_threads(
        &board,
        &tt,
        &control,
        o.threads,
        g.limits.max_depth,
        &opts,
        &|s: &mut Searcher| {
            s.currmove = Some(report_currmove);
        },
        &mut |i: &SearchInfo| {
            if i.multipv <= shown {
                send(&info_line(
                    i,
                    show_wdl.then(|| strength::wdl(i.score, material)),
                ));
            }
        },
    );
    // With "infinite" or while pondering, bestmove waits for "stop" or "ponderhit".
    while (g.infinite || control.is_pondering()) && !halt.load(Ordering::Relaxed) {
        thread::sleep(Duration::from_millis(1));
    }
    if lines.is_empty() {
        send("bestmove 0000");
        return;
    }
    let pick = skill.pick(&lines, random());
    let best = &lines[pick];
    match best.pv.get(1) {
        Some(p) if o.ponder => send(&format!("bestmove {} ponder {}", best.mv.uci(), p.uci())),
        _ => send(&format!("bestmove {}", best.mv.uci())),
    }
}

// MARK: Developer commands

/// Positions for `bench` and `speedtest`: openings, middlegames, endgames and move-generation
/// stress tests. Changing them changes the bench signature.
const BENCH: [&str; 12] = [
    START_FEN,
    "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1",
    "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1",
    "r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq - 0 1",
    "rnbq1k1r/pp1Pbppp/2p5/8/2B5/8/PPP1NnPP/RNBQK2R w KQ - 1 8",
    "r4rk1/1pp1qppp/p1np1n2/2b1p1B1/2B1P1b1/P1NP1N2/1PP1QPPP/R4RK1 w - - 0 10",
    "r1bqkbnr/pppp1ppp/2n5/4p3/4P3/5N2/PPPP1PPP/RNBQKB1R w KQkq - 2 3",
    "r2q1rk1/pp2bppp/2n1pn2/3p4/2PP4/2N1PN2/PP2BPPP/R2QK2R w KQ - 0 9",
    "2r3k1/5pp1/p3p2p/1p1nP3/3P4/P4N1P/1P3PP1/2R3K1 w - - 0 25",
    "8/8/4k3/3p4/3P1K2/8/8/8 w - - 0 50",
    "6k1/5ppp/8/8/8/8/5PPP/R5K1 w - - 0 1",
    "r1b2rk1/2q1bppp/p2p1n2/np2p3/3PP3/2P2N1P/PPB2PP1/RNBQR1K1 w - - 0 12",
];

/// `bench [hash] [threads] [depth]`, or `bench <depth>`: a fixed search of set positions.
///
/// With one thread the node total is the engine's signature: it changes only when the search or
/// evaluation changes.
fn bench(args: &[&str]) {
    let nums: Vec<u64> = args.iter().filter_map(|a| a.parse().ok()).collect();
    let (hash, threads, depth) = match nums.as_slice() {
        [d] => (16, 1, *d as u32),
        [h, t] => (*h as usize, *t as usize, 10),
        [h, t, d, ..] => (*h as usize, *t as usize, *d as u32),
        _ => (16, 1, 10),
    };
    let start = Instant::now();
    let mut nodes = 0u64;
    for (i, fen) in BENCH.iter().enumerate() {
        let board = Board::from_fen(fen).expect("bench position");
        // A fresh table per position keeps the results independent of each other.
        let tt = Arc::new(TranspositionTable::new(hash));
        let control = SearchControl::new(&Limits::depth(depth));
        search_threads(
            &board,
            &tt,
            &control,
            threads.max(1),
            depth,
            &RootOptions::default(),
            &|_: &mut Searcher| {},
            &mut |_: &SearchInfo| {},
        );
        let n = control.nodes.load(Ordering::Relaxed);
        eprintln!("Position: {}/{} ({fen}): {n} nodes", i + 1, BENCH.len());
        nodes += n;
    }
    let ms = start.elapsed().as_millis().max(1);
    send(&format!(
        "bench depth {depth}: {nodes} nodes {} nps {ms} ms",
        nodes as u128 * 1000 / ms
    ));
    send("===========================");
    send(&format!("Total time (ms) : {ms}"));
    send(&format!("Nodes searched  : {nodes}"));
    send(&format!("Nodes/second    : {}", nodes as u128 * 1000 / ms));
}

/// `speedtest [threads] [seconds]`: nodes per second with all threads on a fixed set. `hash` is
/// in MB. The time is divided evenly among the positions.
fn speedtest(args: &[&str], hash: usize) {
    let threads = args
        .first()
        .and_then(|a| a.parse().ok())
        .unwrap_or_else(|| {
            thread::available_parallelism()
                .map(|n| n.get())
                .unwrap_or(1)
        });
    let seconds: u64 = args.get(1).and_then(|a| a.parse().ok()).unwrap_or(30);
    let per = Duration::from_millis(seconds * 1000 / BENCH.len() as u64);
    let tt = Arc::new(TranspositionTable::new(hash));
    let mut nodes = 0u64;
    let start = Instant::now();
    for fen in BENCH {
        let board = Board::from_fen(fen).unwrap();
        let control = SearchControl::new(&Limits::time(per));
        search_threads(
            &board,
            &tt,
            &control,
            threads,
            64,
            &RootOptions::default(),
            &|_: &mut Searcher| {},
            &mut |_: &SearchInfo| {},
        );
        nodes += control.nodes.load(Ordering::Relaxed);
    }
    let ms = start.elapsed().as_millis().max(1);
    send(&format!(
        "Version          : Epsilon Chess {}",
        env!("CARGO_PKG_VERSION")
    ));
    send(&format!("Threads          : {threads}"));
    send(&format!("Hash (MB)        : {hash}"));
    send(&format!("Total nodes      : {nodes}"));
    send(&format!("Total time (ms)  : {ms}"));
    send(&format!("Nodes/second     : {}", nodes as u128 * 1000 / ms));
}

/// Prints the board from White's side.
fn display(b: &Board) {
    display_from(b, false);
}

/// Prints the board, seen by Black if `black` is set, with FEN, hash key and checking pieces.
fn display_from(b: &Board, black: bool) {
    let mut out = String::from("\n +---+---+---+---+---+---+---+---+\n");
    for row in 0..8 {
        let rank = if black { row } else { 7 - row };
        for column in 0..8 {
            let file = if black { 7 - column } else { column };
            let p = b.mailbox[rank * 8 + file];
            // 12 marks an empty square; 0 to 11 index the letters by color and kind.
            let c = if p as usize >= 12 {
                ' '
            } else {
                "PNBRQKpnbrqk".as_bytes()[p as usize] as char
            };
            out.push_str(&format!(" | {c}"));
        }
        out.push_str(&format!(
            " | {}\n +---+---+---+---+---+---+---+---+\n",
            rank + 1
        ));
    }
    out.push_str(if black {
        "   h   g   f   e   d   c   b   a\n"
    } else {
        "   a   b   c   d   e   f   g   h\n"
    });
    send(&out);
    send(&format!("Fen: {}", b.to_fen()));
    send(&format!("Key: {:016X}", b.hash));
    let us = b.side;
    let ks = b.king_square(us);
    let checkers: Vec<String> = epsilon_engine::rules::squares(b.attackers_bb(ks, 1 - us))
        .into_iter()
        .map(epsilon_engine::types::square_name)
        .collect();
    send(&format!("Checkers: {}", checkers.join(" ")));
}

/// Prints the evaluation term by term, for both sides and both game phases (MG middlegame, EG
/// endgame).
fn eval_command(b: &Board) {
    let d = eval::detailed_breakdown(b);
    let s = &d.summary;
    send("        Term      |    White    |    Black    |    Total");
    send("                  |   MG    EG  |   MG    EG  |   MG    EG");
    send(" -----------------+-------------+-------------+------------");
    let row = |name: &str, v: &[eval::Score; 2]| {
        send(&format!(
            " {name:<16} | {:5} {:5} | {:5} {:5} | {:5} {:5}",
            v[0].0,
            v[0].1,
            v[1].0,
            v[1].1,
            v[0].0 - v[1].0,
            v[0].1 - v[1].1
        ))
    };
    row("Material", &s.material);
    row("Position", &s.position);
    row("Mobility", &s.mobility);
    row("Pawns (total)", &s.pawns);
    row("  Doubled", &d.doubled_pawns);
    row("  Isolated", &d.isolated_pawns);
    row("  Passed", &d.passed_pawns);
    row("  Connected", &d.connected_pawns);
    row("Pieces (total)", &s.pieces);
    row("  Bishop pair", &d.bishop_pair);
    row("  Rook open", &d.rook_open_file);
    row("  Rook semi-open", &d.rook_semi_open_file);
    row("  Rook 7th", &d.rook_seventh);
    row("King (total)", &s.king);
    row("  Shelter", &d.king_shelter);
    row("  Zone attacks", &d.king_attacks);
    send(" -----------------+-------------+-------------+------------");
    send(&format!(
        " Phase: {}/{}  MG: {:+} cp  EG: {:+} cp  Scale: {}/64  Scaled EG: {:+} cp",
        s.phase,
        eval::MAX_PHASE,
        d.mg,
        d.eg,
        s.scale,
        d.scaled_eg
    ));
    send(&format!(
        " Tempo (White POV): {:+} cp ({:+} cp for side to move)",
        d.tempo,
        eval::TEMPO
    ));
    send(&format!(
        " Final evaluation: {:+.2} ({:+} cp, white side), hand-written evaluation",
        s.total as f64 / 100.0,
        s.total
    ));
    send(&format!(
        " Static eval (side to move): {:+} cp ({:+.2})",
        d.side_to_move_total,
        d.side_to_move_total as f64 / 100.0
    ));
}

/// Quotes and escapes a string for JSON.
fn json_escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 2);
    out.push('"');
    for ch in s.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

/// Prints the build details that `build.rs` recorded.
fn compiler_command() {
    send(&format!("Compiled by       : {}", env!("EPSILON_RUSTC")));
    send(&format!("Compilation target: {}", env!("EPSILON_TARGET")));
    send(&format!("Build profile     : {}", env!("EPSILON_PROFILE")));
    send(&format!("Build commit      : {}", env!("EPSILON_GIT_HASH")));
    send(&format!(
        "Build dirty       : {}",
        env!("EPSILON_GIT_DIRTY")
    ));
    send(&format!(
        "Cargo features    : {}",
        env!("EPSILON_CARGO_FEATURES")
    ));
    send(&format!(
        "Evaluation        : {}",
        env!("EPSILON_EVAL_KIND")
    ));
    send(&format!(
        "Tablebase policy  : {}",
        env!("EPSILON_TB_POLICY")
    ));
}

/// Build details as JSON, along with the statements that make up the classical engine policy. A
/// test and `scripts/audit_classical.py` check them.
fn audit_json() -> String {
    // Unknown (no git at build time) becomes null rather than a guess.
    let dirty = match env!("EPSILON_GIT_DIRTY") {
        "true" => "true",
        "false" => "false",
        _ => "null",
    };
    format!(
        "{{\"package\":{},\"version\":{},\"commit\":{},\"dirty\":{dirty},\"rustc\":{},\"target\":{},\"profile\":{},\"features\":{},\"evalKind\":{},\"neuralNetwork\":false,\"externalMoveDelegation\":false,\"networkLoading\":false,\"tablebasePolicy\":{},\"ownBookCompiled\":true}}",
        json_escape(env!("CARGO_PKG_NAME")),
        json_escape(env!("CARGO_PKG_VERSION")),
        json_escape(env!("EPSILON_GIT_HASH")),
        json_escape(env!("EPSILON_RUSTC")),
        json_escape(env!("EPSILON_TARGET")),
        json_escape(env!("EPSILON_PROFILE")),
        json_escape(env!("EPSILON_CARGO_FEATURES")),
        json_escape(env!("EPSILON_EVAL_KIND")),
        json_escape(env!("EPSILON_TB_POLICY")),
    )
}

// MARK: Main loop

/// Starts UCI mode without arguments, as GUIs do, or else runs a command-line command. Exits
/// with status 2 on a usage error.
fn main() {
    let args: Vec<_> = std::env::args().skip(1).collect();
    if args.is_empty() || args == ["uci"] {
        uci();
    } else if let Err(message) = cli::run(&args) {
        eprintln!("epsilon-engine: {message}\nRun epsilon-engine --help for usage.");
        std::process::exit(2);
    }
}

/// The UCI main loop. Returns on `quit` or at the end of input.
fn uci() {
    let (tx, rx) = mpsc::channel::<String>();
    // Standard input is read on its own thread. It ends with the process.
    thread::spawn(move || {
        for line in io::stdin().lock().lines() {
            let Ok(line) = line else { break };
            if tx.send(line).is_err() {
                break;
            }
        }
    });

    let mut board = Board::start();
    let mut o = Options::default();
    let mut tt = Arc::new(TranspositionTable::new(o.hash_mb));
    // The running search: its thread, control and halt flag.
    let mut worker: Option<(thread::JoinHandle<()>, Arc<SearchControl>, Arc<AtomicBool>)> = None;
    // Stops the running search, waits for it to print its move, and clears the slot.
    let finish =
        |worker: &mut Option<(thread::JoinHandle<()>, Arc<SearchControl>, Arc<AtomicBool>)>| {
            if let Some((handle, control, halt)) = worker.take() {
                halt.store(true, Ordering::Relaxed);
                control.stop.store(true, Ordering::Relaxed);
                let _ = handle.join();
            }
        };

    while let Ok(line) = rx.recv() {
        log(">>", &line);
        let tokens: Vec<&str> = line.split_whitespace().collect();
        let Some(&command) = tokens.first() else {
            continue;
        };
        match command {
            "help" => send(cli::UCI_HELP),
            "version" => send(env!("CARGO_PKG_VERSION")),
            "uci" => {
                send(&format!(
                    "id name Epsilon Chess {}",
                    env!("CARGO_PKG_VERSION")
                ));
                send("id author Epsilon Records");
                print_options();
                send("uciok");
            }
            "isready" => send("readyok"),
            "ucinewgame" => {
                finish(&mut worker);
                board = Board::start();
                tt.clear();
            }
            "position" => {
                // A refused position is reported, and the previous one stays.
                finish(&mut worker);
                match Board::parse_position_command(&tokens[1..].join(" ")) {
                    Ok(b) => board = b,
                    Err(reason) => send(&format!("info string position refused: {reason}")),
                }
            }
            "go" => {
                finish(&mut worker);
                if let Some(d) = value(&tokens, "perft") {
                    perft(&mut board, d as u32);
                    continue;
                }
                let g = parse_go(&tokens, &mut board, &o);
                let control = SearchControl::with_ponder(&g.limits, g.ponder);
                let halt = Arc::new(AtomicBool::new(false));
                let (b, oo, t, c, h) = (
                    board.clone(),
                    o.clone(),
                    tt.clone(),
                    control.clone(),
                    halt.clone(),
                );
                let handle = thread::Builder::new()
                    // The search recurses deeply and keeps move lists on the stack, so reserve
                    // 32 MB.
                    .stack_size(32 << 20)
                    .spawn(move || go(b, g, oo, t, c, h))
                    .expect("search thread");
                worker = Some((handle, control, halt));
            }
            "stop" => finish(&mut worker),
            "ponderhit" => {
                // The opponent played the expected move: the clock starts now.
                if let Some((_, control, _)) = &worker {
                    control.ponderhit();
                }
            }
            "setoption" => {
                // Names are case-insensitive and may contain spaces. The value keeps its case,
                // because it can be a file path.
                let text = tokens.join(" ");
                let lower = text.to_lowercase();
                let name_end = lower.find(" value ").unwrap_or(lower.len());
                let name = lower
                    .get("setoption name ".len()..name_end)
                    .unwrap_or("")
                    .trim()
                    .to_string();
                let raw_value = text
                    .get(name_end + " value ".len()..)
                    .unwrap_or("")
                    .trim()
                    .to_string();
                let v = raw_value.to_lowercase();
                let num = v.parse::<u64>().ok();
                let on = v == "true";
                match name.as_str() {
                    "hash" => {
                        finish(&mut worker);
                        o.hash_mb = num.unwrap_or(16).clamp(1, 65536) as usize;
                        tt = Arc::new(TranspositionTable::new(o.hash_mb));
                    }
                    "clear hash" => tt.clear(),
                    "threads" => o.threads = num.unwrap_or(1).clamp(1, 256) as usize,
                    "multipv" => o.multipv = num.unwrap_or(1).clamp(1, 256) as usize,
                    "ponder" => o.ponder = on,
                    "ownbook" => o.own_book = on,
                    "move overhead" => o.move_overhead = num.unwrap_or(10).min(5000),
                    "nodestime" => o.nodestime = num.unwrap_or(0).min(10000),
                    "skill level" => o.skill = num.unwrap_or(20).min(20) as u32,
                    "uci_limitstrength" => o.limit_strength = on,
                    "uci_elo" => {
                        o.elo = num
                            .unwrap_or(strength::MAX_ELO as u64)
                            .clamp(strength::MIN_ELO as u64, strength::MAX_ELO as u64)
                            as u32
                    }
                    "uci_showwdl" => o.show_wdl = on,
                    "numapolicy" => {
                        send("info string NumaPolicy: threads are not bound to NUMA nodes")
                    }
                    "debug log file" => {
                        let path = raw_value.clone();
                        if let Ok(mut guard) = log_file().lock() {
                            *guard = if path.is_empty() || path == "<empty>" {
                                None
                            } else {
                                OpenOptions::new()
                                    .create(true)
                                    .append(true)
                                    .open(&path)
                                    .ok()
                            };
                        }
                    }
                    _ => send(&format!("info string unknown option {name}")),
                }
            }
            "bench" => bench(&tokens[1..]),
            "speedtest" => speedtest(&tokens[1..], o.hash_mb),
            "perft" => perft(
                &mut board,
                tokens.get(1).and_then(|d| d.parse().ok()).unwrap_or(5),
            ),
            "d" => display(&board),
            "eval" => eval_command(&board),
            "evaljson" => send(&eval::detailed_breakdown(&board).to_json(&board)),
            "flip" => board = board.flipped(),
            "compiler" => compiler_command(),
            "audit" => send(&audit_json()),
            "export_net" => send(
                "info string This engine has no neural network: it uses a hand-written evaluation.",
            ),
            "quit" => {
                finish(&mut worker);
                return;
            }
            _ => send(&format!(
                "Unknown command: '{line}'. Type help for more information."
            )),
        }
    }
    // stdin closed: let a running search finish and answer.
    if let Some((handle, _, _)) = worker.take() {
        let _ = handle.join();
    }
}

/// Counts the leaf positions at `depth` and prints the count below each root move. Comparing
/// these counts with known values tests the move generator.
fn perft(board: &mut Board, depth: u32) {
    let start = Instant::now();
    let mut total = 0;
    if depth > 1 {
        for m in board.legal_moves() {
            board.make(m);
            let n = board.perft(depth - 1);
            board.unmake();
            send(&format!("{}: {n}", m.uci()));
            total += n;
        }
    } else {
        total = board.perft(depth);
    }
    send(&format!(
        "perft {depth}: {total} nodes in {} ms",
        start.elapsed().as_millis()
    ));
}

#[cfg(test)]
mod time_management_tests {
    use super::*;

    /// The soft and hard limits in milliseconds.
    fn durations(g: &Go) -> (u64, u64) {
        let (soft, hard) = g.times.expect("clock limits should be set");
        (soft.as_millis() as u64, hard.as_millis() as u64)
    }

    /// Both limits equal the move time minus the overhead.
    #[test]
    fn fixed_movetime_reserves_move_overhead() {
        let mut board = Board::from_fen(START_FEN).unwrap();
        let options = Options {
            move_overhead: 50,
            ..Default::default()
        };
        let g = parse_go(&["movetime", "1000"], &mut board, &options);
        assert_eq!(durations(&g), (950, 950));
    }

    /// The hard limit stays within 40 percent of the clock.
    #[test]
    fn clock_allocation_respects_increment_and_hard_cap() {
        let mut board = Board::from_fen(START_FEN).unwrap();
        let options = Options::default();
        let g = parse_go(
            &["wtime", "60000", "winc", "2000", "movestogo", "30"],
            &mut board,
            &options,
        );
        let (soft, hard) = durations(&g);
        assert!(soft > 0);
        assert!(hard >= soft);
        assert!(hard <= 24_000);
    }

    /// With 50 ms left after overhead, no limit exceeds 50 ms.
    #[test]
    fn low_clock_never_allocates_more_than_available_after_overhead() {
        let mut board = Board::from_fen(START_FEN).unwrap();
        let options = Options {
            move_overhead: 100,
            ..Default::default()
        };
        let g = parse_go(
            &["wtime", "150", "winc", "0", "movestogo", "10"],
            &mut board,
            &options,
        );
        let (soft, hard) = durations(&g);
        assert!(soft >= 1);
        assert!(hard >= soft);
        assert!(hard <= 50);
    }

    /// 40 percent of Black's 12 seconds is 4.8 seconds.
    #[test]
    fn black_clock_is_used_when_black_is_to_move() {
        let mut board =
            Board::from_fen("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR b KQkq - 0 1").unwrap();
        let options = Options::default();
        let g = parse_go(
            &["wtime", "50000", "btime", "12000", "binc", "500"],
            &mut board,
            &options,
        );
        let (soft, hard) = durations(&g);
        assert!(soft > 0 && hard >= soft);
        assert!(hard <= 4_800);
    }

    /// `nodestime` replaces the time limits with a node limit.
    #[test]
    fn node_time_mode_uses_deterministic_node_budget() {
        let mut board = Board::from_fen(START_FEN).unwrap();
        let options = Options {
            nodestime: 100,
            ..Default::default()
        };
        let g = parse_go(
            &["wtime", "30000", "winc", "0", "movestogo", "30"],
            &mut board,
            &options,
        );
        assert!(g.times.is_none());
        assert!(g.limits.nodes.unwrap() > 0);
    }

    /// An explicit node limit and the one from `nodestime` combine to the smaller.
    #[test]
    fn node_time_respects_the_tighter_node_limit() {
        let mut board = Board::start();
        let options = Options {
            nodestime: 10,
            ..Options::default()
        };
        // After overhead, 20,000 ms / 10 moves at 10 nodes/ms gives 20,000 nodes.
        for (requested, expected) in [("1024", 1024), ("30000", 20000)] {
            let g = parse_go(
                &["nodes", requested, "wtime", "20010", "movestogo", "10"],
                &mut board,
                &options,
            );
            assert_eq!(g.limits.nodes, Some(expected));
        }
    }

    /// The node cap has to be part of the limits before the control copies them.
    #[test]
    fn skill_node_cap_applies_before_search_control_is_created() {
        let mut board = Board::start();
        let options = Options {
            skill: 0,
            ..Options::default()
        };
        assert_eq!(
            parse_go(&["movetime", "1000"], &mut board, &options)
                .limits
                .nodes,
            Some(3200)
        );
        assert_eq!(
            parse_go(&["nodes", "1024"], &mut board, &options)
                .limits
                .nodes,
            Some(1024)
        );
    }

    /// The audit output states the classical engine policy.
    #[test]
    fn classical_audit_json_reports_build_metadata() {
        let j = audit_json();
        assert!(j.contains("\"package\":\"epsilon-engine\""), "{j}");
        assert!(j.contains("\"evalKind\":\"classical-only\""), "{j}");
        assert!(j.contains("\"neuralNetwork\":false"), "{j}");
        assert!(j.contains("\"externalMoveDelegation\":false"), "{j}");
        assert!(j.contains("\"networkLoading\":false"), "{j}");
        assert!(j.contains("\"features\":\"none\""), "{j}");
    }
}
