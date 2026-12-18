use epsilon_engine::Board;
use std::io::{BufRead, BufReader, Write};
use std::process::{Command, Stdio};
use std::sync::mpsc;
use std::thread;
use std::time::{Duration, Instant};

#[test]
fn uci_ponder_session() {
    let mut engine = Command::new(env!("CARGO_BIN_EXE_epsilon-engine"))
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    let mut input = engine.stdin.take().unwrap();
    let output = engine.stdout.take().unwrap();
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
    depth_two();
    check_moves();
    send("quit");
    assert!(engine.wait().unwrap().success());
    reader.join().unwrap();
    assert!(rx.try_recv().is_err());
}
