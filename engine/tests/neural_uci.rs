use std::io::Write;
use std::process::{Command, Stdio};

fn run(commands: &str) -> String {
    let mut child = Command::new(env!("CARGO_BIN_EXE_epsilon-engine"))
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
    assert!(output.contains("Material"));
    assert_eq!(
        output.contains("option name EpsilonEvaluator type combo default Classical"),
        cfg!(feature = "neural")
    );
    assert!(!output.contains("Neural v1"));
}

#[cfg(feature = "neural")]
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
        assert!(output.contains("Material"));
    }
}

#[cfg(feature = "neural")]
#[test]
fn replay_pilot_and_check_split() {
    use epsilon_engine::{neural::Features, Game, START_FEN};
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
