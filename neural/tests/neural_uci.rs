use std::io::Write;
use std::process::{Command, Stdio};

fn run(commands: &str) -> String {
    let mut child = Command::new(env!("CARGO_BIN_EXE_epsilon-neural"))
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    child
        .stdin
        .take()
        .unwrap()
        .write_all(commands.as_bytes())
        .unwrap();
    let result = child.wait_with_output().unwrap();
    assert!(result.status.success());
    String::from_utf8(result.stdout).unwrap()
}

#[test]
fn classical_is_default() {
    let output = run("uci\neval\n");
    assert!(output.contains("Classical side-to-move cp"));
    assert_eq!(
        output.contains("option name EpsilonEvaluator type combo default Classical"),
        true
    );
    assert!(!output.contains("Neural v1"));
}

#[test]
fn opt_in_and_fallback() {
    let output = run("setoption name EpsilonEvaluator value Neural\neval\ngo depth 2\n");
    assert!(output.contains("info string EpsilonEvaluator Neural v1"));
    assert!(output.contains("Neural v1 side-to-move cp"));
    let mv = output
        .lines()
        .find_map(|s| s.strip_prefix("bestmove "))
        .unwrap()
        .split_whitespace()
        .next()
        .unwrap();
    assert!(epsilon_engine::Board::start().parse_uci(mv).is_some());
    for value in ["Classical", "invalid"] {
        let output = run(&format!("setoption name EpsilonEvaluator value Neural\nsetoption name EpsilonEvaluator value {value}\neval\n"));
        assert!(output.contains("info string EpsilonEvaluator Classical"));
        assert!(output.contains("Classical side-to-move cp"));
    }
}

#[test]
fn replay_pilot_and_check_split() {
    use epsilon_engine::{Game, START_FEN};
    use epsilon_neural::Features;
    use std::collections::BTreeSet;
    let mut openings = [BTreeSet::new(), BTreeSet::new()];
    let mut positions = [BTreeSet::new(), BTreeSet::new()];
    for row in include_str!("../../training/pilot-v1/games.tsv")
        .lines()
        .skip(1)
    {
        let fields = row.split('\t').collect::<Vec<_>>();
        let split = match fields[1] {
            "train" => 0,
            "held" => 1,
            _ => panic!("invalid split"),
        };
        let mut game = Game::new(START_FEN).unwrap();
        for (ply, mv) in fields[4].split_whitespace().enumerate() {
            if ply == 0 {
                openings[split].insert(mv);
            }
            if ply >= 4 {
                positions[split].insert(Features::extract(game.current()));
            }
            assert!(game.play_uci(mv));
            game.claim_draw(None);
        }
        let result = game.result().unwrap();
        assert_eq!(result.key(), fields[2]);
        assert_eq!(
            match result.winner() {
                Some(0) => "1-0",
                None => "1/2-1/2",
                _ => "0-1",
            },
            fields[3]
        );
    }
    assert!(openings[0].is_disjoint(&openings[1]));
    assert!(positions[0].is_disjoint(&positions[1]));
    assert_eq!([positions[0].len(), positions[1].len()], [1747, 384]);
}

#[test]
fn both_modes_report_signed_mate_moves_and_ordinary_centipawns() {
    for mode in ["Neural", "Classical"] {
        let select = format!("setoption name EpsilonEvaluator value {mode}\n");
        for (fen, depth, distance, best) in [
            ("7k/8/5KQ1/8/8/8/8/8 w - - 0 1", 2, 1, "g6g7"),
            ("7k/8/5K2/6Q1/8/8/8/8 b - - 0 1", 4, -1, "h8h7"),
            ("5r1k/6pp/7N/3Q4/8/8/8/6K1 w - - 0 1", 4, 2, "d5g8"),
            ("5rk1/6pp/7N/3Q4/8/8/8/6K1 b - - 0 1", 4, -2, "g8h8"),
        ] {
            let out = run(&format!("{select}position fen {fen}\ngo depth {depth}\n"));
            let last = out
                .lines()
                .rev()
                .find(|line| line.starts_with("info depth "))
                .unwrap();
            assert!(last.contains(&format!(" score mate {distance} ")), "{out}");
            assert!(
                out.lines().any(|line| line == format!("bestmove {best}")),
                "{out}"
            );
        }
        let out = run(&format!("{select}position startpos\ngo depth 2\n"));
        let scores: Vec<_> = out
            .lines()
            .filter_map(|line| line.split_once(" score "))
            .collect();
        assert!(!scores.is_empty(), "{out}");
        for (_, score) in scores {
            let cp: i32 = score
                .strip_prefix("cp ")
                .unwrap()
                .split_whitespace()
                .next()
                .unwrap()
                .parse()
                .unwrap();
            assert!(cp.abs() < 29_936, "{out}");
        }
    }
}

#[test]
fn train_and_use_policy_checkpoint() {
    let path = std::env::temp_dir().join(format!("epsilon  policy {}.bin", std::process::id()));
    let train = || {
        Command::new(env!("CARGO_BIN_EXE_selfplay"))
            .arg(&path)
            .args(["18", "1", "2"])
            .output()
            .unwrap()
    };
    let first = train();
    assert!(first.status.success(), "{:?}", first);
    let bytes = std::fs::read(&path).unwrap();
    assert_ne!(bytes, epsilon_neural::policy::Network::new(18).encode());
    let commands=format!("setoption name PolicyFile value {}\nsetoption name EpsilonEvaluator value PolicyValue\neval\ngo nodes 32\n",path.display());
    let output = run(&commands);
    std::fs::remove_file(&path).unwrap();
    assert!(train().status.success());
    assert_eq!(bytes, std::fs::read(&path).unwrap());
    std::fs::remove_file(&path).unwrap();
    assert!(
        output.contains("PolicyValue side-to-move") && output.contains("info nodes 32"),
        "{output}"
    );
    let best = output.split("bestmove ").last().unwrap().trim();
    assert!(epsilon_engine::Board::start().parse_uci(best).is_some());
    assert!(run(&commands).contains("Classical side-to-move"));
}

#[test]
fn invalid_policy_preserves_neural() {
    let output=run("setoption name EpsilonEvaluator value Neural\nsetoption name PolicyFile value <empty>\neval\n");
    assert!(output.contains("invalid PolicyFile, using Neural v1"));
    assert!(output.contains("Neural v1 side-to-move"));
}

#[test]
fn resuming_with_next_seed_matches_uninterrupted_training() {
    use epsilon_neural::policy::Network;
    let mut continuous = Network::new(18);
    let mut seed = 18;
    continuous.train_game(&mut seed, 2).unwrap();
    let mut resumed = Network::read(continuous.encode().as_slice()).unwrap();
    let mut next = seed;
    let expected = continuous.train_game(&mut seed, 2).unwrap();
    assert_eq!(resumed.train_game(&mut next, 2), Some(expected));
    assert_eq!(next, seed);
    assert_eq!(continuous.encode(), resumed.encode());
}
