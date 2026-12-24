//! Pondering through the UCI binary: thinking on the opponent's time.
//!
//! `go ponder` searches the position after an expected reply. `ponderhit` says that the reply
//! was played, and starts the clock. Until then, or until `stop`, the engine must not answer.

use epsilon_engine::Board;
use std::io::{BufRead, BufReader, Write};
use std::process::{Command, Stdio};
use std::sync::mpsc;
use std::thread;
use std::time::{Duration, Instant};

/// One session that covers a timed ponder search, a finished search that has to wait, and early
/// hits.
#[test]
fn uci_ponder_session() {
    let mut engine = Command::new(env!("CARGO_BIN_EXE_epsilon-engine"))
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    let mut input = engine.stdin.take().unwrap();
    let output = engine.stdout.take().unwrap();
    // Collect only the lines the test waits for. The channel allows receiving with a timeout.
    let (tx, rx) = mpsc::channel();
    let reader = thread::spawn(move || {
        for line in BufReader::new(output).lines() {
            let line = line.unwrap();
            if line == "readyok"
                || line.starts_with("bestmove ")
                || line.starts_with("info depth 2 ")
            {
                tx.send(line).unwrap();
            }
        }
    });
    let mut send = |commands: &str| writeln!(input, "{commands}").unwrap();
    let receive = || rx.recv_timeout(Duration::from_secs(5)).unwrap();
    let depth_two = || assert!(receive().starts_with("info depth 2 "));
    // The suggested reply must be legal after the best move.
    let check_moves = || {
        let line = receive();
        let words: Vec<_> = line.split_whitespace().collect();
        let ["bestmove", best, "ponder", reply] = words.as_slice() else {
            panic!("expected bestmove and ponder reply, got {line}");
        };
        let mut board = Board::start();
        let mv = board.parse_uci(best).expect("legal bestmove");
        board.play(mv);
        assert!(board.parse_uci(reply).is_some(), "{line}");
    };

    send("setoption name OwnBook value false\nsetoption name Ponder value true\nposition startpos\nisready");
    assert_eq!(receive(), "readyok");
    send("go ponder movetime 110");
    // No answer before the hit, although the move time has passed long ago.
    depth_two();
    assert_eq!(
        rx.recv_timeout(Duration::from_millis(300)),
        Err(mpsc::RecvTimeoutError::Timeout)
    );
    let hit = Instant::now();
    send("ponderhit");
    check_moves();
    // Allow adaptive soft limits and scheduling jitter on the 100 ms net budget.
    assert!(
        hit.elapsed() >= Duration::from_millis(40),
        "returned too soon after hit"
    );

    // A completed depth-limited search still waits for stop. A stray hit must
    // neither produce a second bestmove nor carry over to the next search.
    send("position startpos\ngo ponder depth 2");
    depth_two();
    assert_eq!(
        rx.recv_timeout(Duration::from_millis(100)),
        Err(mpsc::RecvTimeoutError::Timeout)
    );
    send("stop\nponderhit\nisready");
    check_moves();
    assert_eq!(receive(), "readyok");
    send("position startpos\ngo ponder depth 3\nponderhit\nponderhit");
    // Hits that arrive at once, and twice, still produce exactly one answer.
    depth_two();
    check_moves();
    send("quit");
    assert!(engine.wait().unwrap().success());
    reader.join().unwrap();
    // Nothing else was printed.
    assert!(rx.try_recv().is_err());
}
