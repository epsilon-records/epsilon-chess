//! The command-line interface. Shell commands share the game rules, teaching search and JSON
//! with the app.
//!
//! [`run`] parses one command with its options and executes it. `play` starts an interactive
//! game. All input is validated here, and errors return as text for `main` to print.
use super::{audit_json, bench, compiler_command, display, eval_command, perft, send, speedtest};
use epsilon_engine::procedure::{Decision, ProcedureEngine, ProcedureLimits};
use epsilon_engine::{eval, ffi, strength, validate_fen, Game, Move, START_FEN};
use std::io::{self, BufRead, IsTerminal, Write};
use std::time::Duration;

/// Help for the UCI mode, shown by its `help` command.
pub const UCI_HELP: &str = "UCI: uci, isready, ucinewgame, setoption name NAME [value VALUE],
position startpos|fen FEN [moves ...], go depth N|movetime MS|infinite,
stop, ponderhit, quit. Diagnostics: d, flip, eval, evaljson, perft N,
bench, speedtest, compiler, audit, version, export_net.
For interactive chess start epsilon-engine play from your shell.";

/// Help for the shell commands.
const HELP: &str = "Usage: epsilon-engine [COMMAND] [OPTIONS]

  play                  Play Epsilon or both sides in a terminal
  analyze               Explain the best move and expected line
  bestmove              Print one UCI move (0000 when the game is over)
  board (d)             Display the position
  fen                   Print the current FEN
  pgn                   Export the replayed game as PGN
  moves                 List legal moves in UCI and SAN
  status                Show turn, opening and result
  eval                  Show the static evaluation
  perft N               Count legal move paths at depth 0 through 10
  uci                   Read UCI commands from stdin (default)
  audit, compiler       Report engine and build details
  bench [DEPTH | HASH THREADS [DEPTH]], speedtest [THREADS [SECONDS]]
  help, --help, -h      Show this help
  version, --version, -V

Position: --fen 'FEN' (six fields), --moves MOVE ... (SAN or UCI)
Search:   --depth 1..64 or --movetime 1..600000 (ms), --elo 1000..2400
Play:     --side white|black|both (default white)
JSON:     --json with status, eval or analyze

Examples:
  epsilon-engine play --side black --elo 1600
  epsilon-engine analyze --moves e4 e5 Nf3 --depth 5 --json
  epsilon-engine perft 3";

/// Help within an interactive game.
const PLAY_HELP: &str = "Enter a move (e4, e2e4, O-O, e7e8q), or:
  board, flip, fen, moves, history, pgn, status, hint, eval, undo, redo, new,
  claim [move], resign, help, quit";

/// Parses a number within an inclusive range.
fn number(text: &str, min: u32, max: u32) -> Result<u32, String> {
    text.parse()
        .ok()
        .filter(|n| (min..=max).contains(n))
        .ok_or_else(|| format!("expected {min}..{max}, got {text:?}"))
}

/// Finds the legal move written as `text`, in UCI or algebraic notation.
fn resolve(game: &mut Game, text: &str) -> Result<Move, String> {
    let board = game.current_mut();
    // Accept castling written with zeros, 0-0. No other algebraic move contains a zero.
    let san = text.replace('0', "O");
    for mv in board.legal_moves() {
        if mv.uci() == text {
            return Ok(mv);
        }
        let name = board.san(mv);
        // The signs for check and mate are optional.
        if name == san || name.trim_end_matches(['+', '#']) == san {
            return Ok(mv);
        }
    }
    Err(format!(
        "illegal move {text:?} at ply {}",
        game.moves.len() + 1
    ))
}

/// Prints the game as PGN, the standard text format for chess games. `start` is the validated
/// starting FEN.
fn pgn(game: &Game, start: &str) {
    let result = match game.result() {
        None => "*",
        Some(r) => match r.winner() {
            Some(0) => "1-0",
            Some(_) => "0-1",
            None => "1/2-1/2",
        },
    };
    send(&format!(
        r#"[Event "Epsilon Chess"]
[Site "?"]
[Date "????.??.??"]
[Round "?"]
[White "?"]
[Black "?"]
[Result "{result}"]"#
    ));
    // The format requires these two tags when the game does not begin from the standard
    // position.
    if start != START_FEN {
        send(&format!(
            r#"[SetUp "1"]
[FEN "{start}"]"#
        ));
    }
    send("");
    let initial = epsilon_engine::Board::from_fen(start).expect("validated starting position");
    let mut line = String::new();
    for (i, san) in game.sans.iter().enumerate() {
        // Counts from White's first move, so even plies are White's even if Black starts.
        let ply = i + initial.side;
        let number = initial.fullmove as usize + ply / 2;
        let token = if ply.is_multiple_of(2) {
            format!("{number}. {san}")
            // A game that begins with Black's move marks the missing White move with dots.
        } else if i == 0 {
            format!("{number}... {san}")
        } else {
            san.clone()
        };
        // Wrap well within the 80 columns that PGN export allows.
        if line.len() + token.len() + 1 > 70 {
            send(&line);
            line.clear();
        }
        if !line.is_empty() {
            line.push(' ');
        }
        line.push_str(&token);
    }
    if !line.is_empty() {
        line.push(' ');
    }
    // The movetext ends with the result.
    line.push_str(result);
    send(&line);
}

/// Prints the opening, if known, and the result or the side to move.
fn status(game: &Game) {
    if let Some((eco, name)) = game.opening() {
        send(&format!("{eco} {name}"));
    }
    if let Some(result) = game.result() {
        send(&result.description());
    } else {
        let board = game.current();
        let side = ["White", "Black"][board.side];
        send(&format!(
            "{side} to move{}",
            if board.in_check() { " (check)" } else { "" }
        ));
    }
}

/// Lists the legal moves in both notations.
fn moves(game: &mut Game) {
    if game.result().is_some() {
        send("No moves. Game over.");
        return;
    }
    let board = game.current_mut();
    for mv in board.legal_moves() {
        send(&format!("{}  {}", mv.uci(), board.san(mv)));
    }
}

/// Prints a decision with the note for each step.
fn explain(d: &Decision) {
    send(&format!("{} ({})  {}", d.san, d.mv.uci(), d.summary));
    if let Some(score) = &d.evaluation {
        send(&format!("Score for side to move: {score}"));
    }
    if !d.line.is_empty() {
        send(&format!("Line: {}", d.line));
    }
    for note in &d.notes {
        send(&format!("{}: {}", note.step.title(), note.text));
    }
}

/// The engine's decision, or `None` if the game is over.
fn search(game: &Game, engine: &ProcedureEngine) -> Option<Decision> {
    if game.result().is_some() {
        None
    } else {
        engine.decide(game.current())
    }
}

/// Executes the command line `args`, which must not be empty.
///
/// # Errors
///
/// Returns a message for unknown commands, invalid or duplicate options, invalid positions and
/// illegal moves.
///
/// # Panics
///
/// Panics if `args` is empty.
pub fn run(args: &[String]) -> Result<(), String> {
    let cmd = args[0].as_str();
    let rest = &args[1..];
    // Commands without a position come first.
    match cmd {
        "help" | "--help" | "-h" if rest.is_empty() => {
            send(HELP);
            return Ok(());
        }
        "version" | "--version" | "-V" if rest.is_empty() => {
            send(env!("CARGO_PKG_VERSION"));
            return Ok(());
        }
        "audit" if rest.is_empty() => {
            send(&audit_json());
            return Ok(());
        }
        "compiler" if rest.is_empty() => {
            compiler_command();
            return Ok(());
        }
        "bench" | "speedtest" => {
            // The upper bound of each argument, chosen by how many there are.
            let limits: &[u32] = match (cmd, rest.len()) {
                ("bench", 0..=1) => &[64],
                ("bench", 2..=3) => &[1024, 256, 64],
                ("speedtest", 0..=2) => &[256, 3600],
                _ => return Err(format!("too many arguments to {cmd}")),
            };
            for (arg, &max) in rest.iter().zip(limits) {
                number(arg, 1, max)?;
            }
            let values: Vec<_> = rest.iter().map(String::as_str).collect();
            if cmd == "bench" {
                bench(&values);
            } else {
                speedtest(&values, 16);
            }
            return Ok(());
        }
        "play" | "analyze" | "bestmove" | "pgn" | "board" | "d" | "fen" | "status" | "moves"
        | "eval" | "evaljson" | "perft" => {}
        _ => return Err(format!("unknown command or invalid arguments: {cmd:?}")),
    }

    // The remaining commands take a position and options.
    let mut args = rest.iter().map(String::as_str).peekable();
    let depth = if cmd == "perft" {
        number(args.next().ok_or("perft requires a depth")?, 0, 10)?
    } else {
        0
    };
    let searching = matches!(cmd, "play" | "analyze" | "bestmove");
    let mut limits = ProcedureLimits::play();
    limits.use_book = cmd == "play";
    // The human's color, or `None` for both.
    let mut side = Some(0);
    let mut elo = None;
    let mut fen = START_FEN;
    let mut replay = Vec::new();
    let mut json = cmd == "evaljson";
    let mut seen = std::collections::HashSet::new();
    while let Some(flag) = args.next() {
        if !seen.insert(flag) {
            return Err(format!("duplicate option {flag}"));
        }
        let missing = || format!("missing value for {flag}");
        match flag {
            "--fen" => fen = args.next().ok_or_else(missing)?,
            "--moves" => {
                // Moves continue up to the next option. One argument may hold several moves.
                while args.peek().is_some_and(|s| !s.starts_with("--")) {
                    replay.extend(args.next().unwrap().split_whitespace());
                }
                if replay.is_empty() {
                    return Err(missing());
                }
            }
            "--side" if cmd == "play" => {
                side = match args.next() {
                    Some("white") => Some(0),
                    Some("black") => Some(1),
                    Some("both") => None,
                    _ => return Err("choose --side white, black or both".into()),
                }
            }
            "--depth" if searching => {
                limits = ProcedureLimits::fixed(number(args.next().ok_or_else(missing)?, 1, 64)?)
            }
            "--movetime" if searching => {
                limits.max_depth = 64;
                limits.time =
                    Some(Duration::from_millis(
                        number(args.next().ok_or_else(missing)?, 1, 600000)? as u64,
                    ));
                // An explicit budget asks for analysis, so skip the book.
                limits.use_book = false;
            }
            "--elo" if searching => {
                elo = Some(number(
                    args.next().ok_or_else(missing)?,
                    strength::MIN_ELO,
                    strength::MAX_ELO,
                )?)
            }
            "--json" if matches!(cmd, "analyze" | "status" | "eval") => json = true,
            _ => return Err(format!("unexpected argument {flag:?} for {cmd}")),
        }
    }
    if seen.contains("--depth") && seen.contains("--movetime") {
        return Err("choose depth or movetime".into());
    }
    validate_fen(fen)?;
    let mut game = Game::new(fen).ok_or("invalid FEN")?;
    for token in replay {
        let mv = resolve(&mut game, token)?;
        if !game.play(mv) {
            return Err(format!("game ended before {token}"));
        }
    }
    let mut engine = ProcedureEngine::new(limits);
    if let Some(rating) = elo {
        engine = engine.with_elo(rating);
    }
    match cmd {
        "play" => play(game, side, &engine, fen)?,
        "pgn" => pgn(&game, fen),
        "analyze" | "bestmove" => {
            let decision = search(&game, &engine);
            if cmd == "bestmove" {
                send(&decision.map_or_else(|| "0000".into(), |d| d.mv.uci()));
            } else if json {
                send(&format!(
                    r#"{{"state":{},"decision":{}}}"#,
                    ffi::state_json(&game),
                    decision
                        .as_ref()
                        .map(ffi::decision_json)
                        .unwrap_or_else(|| "null".into())
                ));
            } else {
                status(&game);
                if let Some(d) = decision {
                    explain(&d);
                }
            }
        }
        "perft" => perft(game.current_mut(), depth),
        "status" if json => send(&ffi::state_json(&game)),
        "status" => status(&game),
        "fen" => send(&game.current().to_fen()),
        "moves" => moves(&mut game),
        "eval" | "evaljson" if json => {
            send(&eval::detailed_breakdown(game.current()).to_json(game.current()))
        }
        "eval" => eval_command(game.current()),
        "d" | "board" => display(game.current()),
        _ => unreachable!(),
    }
    Ok(())
}

/// Plays an interactive game. `human` is the human's color, or `None` if they play both sides.
/// `fen` is the starting position for PGN export.
///
/// # Errors
///
/// Returns a message if input or output fails, or if the engine cannot supply a legal move.
fn play(
    mut game: Game,
    human: Option<usize>,
    engine: &ProcedureEngine,
    fen: &str,
) -> Result<(), String> {
    // The state after `--moves`: `new` returns here and `undo` does not go further back.
    let initial = game.clone();
    // Whether the board is shown from Black's side.
    let mut black = human == Some(1);
    // Turns taken back, latest last. Each holds one move, or two with the engine's reply.
    let mut redo: Vec<Vec<Move>> = Vec::new();
    let mut input = io::stdin().lock().lines();
    // Show a prompt to people but not in piped output.
    let terminal = io::stdin().is_terminal();
    // Set when the position changed: the engine may have to move, and the board is shown again.
    let mut changed = true;
    send(PLAY_HELP);
    loop {
        if changed {
            if game.result().is_none() && human.is_some_and(|side| side != game.current().side) {
                let d = engine
                    .decide(game.current())
                    .ok_or("engine returned no move")?;
                if !game.play(d.mv) {
                    return Err("engine returned an illegal move".into());
                }
                send(&format!("Epsilon plays {} ({})", d.san, d.mv.uci()));
            }
            super::display_from(game.current(), black);
            status(&game);
            changed = false;
        }
        if terminal {
            print!("chess> ");
            io::stdout().flush().map_err(|e| e.to_string())?;
        }
        let Some(line) = input.next() else {
            return Ok(());
        };
        let line = line.map_err(|e| e.to_string())?;
        let text = line.trim();
        match text {
            "" => continue,
            "quit" | "exit" => return Ok(()),
            "help" | "?" => send(PLAY_HELP),
            "new" => {
                game = initial.clone();
                redo.clear();
                changed = true;
            }
            "board" | "d" => super::display_from(game.current(), black),
            "flip" => {
                black = !black;
                super::display_from(game.current(), black);
            }
            "fen" => send(&game.current().to_fen()),
            "moves" => moves(&mut game),
            "status" => status(&game),
            "eval" => eval_command(game.current()),
            "pgn" => pgn(&game, fen),
            "history" => {
                send(&game.sans.join(" "));
                send(&format!("position {}", game.position_command()));
            }
            "hint" => {
                if let Some(d) = search(&game, engine) {
                    explain(&d);
                } else {
                    status(&game);
                }
            }
            "undo" => {
                // Undo a human move and its reply together. Never rewind into the supplied opening.
                if game.adjudication.is_some() {
                    game.undo();
                    changed = true;
                    continue;
                }
                // With the human to move, the last two moves are theirs and the reply.
                // Otherwise the human's own move ended the game, or they play both sides.
                let count = if human.is_some_and(|side| side == game.current().side) {
                    2
                } else {
                    1
                };
                if game.moves.len() < initial.moves.len() + count {
                    send("Nothing to undo.");
                    continue;
                }
                redo.push(game.moves[game.moves.len() - count..].to_vec());
                for _ in 0..count {
                    game.undo();
                }
                changed = true;
            }
            "redo" => {
                let Some(turn) = redo.pop() else {
                    send("Nothing to redo.");
                    continue;
                };
                for mv in turn {
                    if !game.play(mv) {
                        return Err("cannot replay turn".into());
                    }
                }
                changed = true;
            }
            // The commands below need a game in progress.
            _ if game.result().is_some() => send("Game over. Use undo, new or quit."),
            "resign" => {
                game.resign(game.current().side);
                redo.clear();
                changed = true;
            }
            _ if text == "claim" || text.starts_with("claim ") => {
                let intended = text.strip_prefix("claim ").map(str::trim);
                let uci = match intended.map(|s| resolve(&mut game, s)).transpose() {
                    Ok(m) => m.map(|mv| mv.uci()),
                    Err(e) => {
                        send(&e);
                        continue;
                    }
                };
                if game.claim_draw(uci.as_deref()) {
                    redo.clear();
                    changed = true;
                } else {
                    send("No draw claim available.");
                }
            }
            _ => match resolve(&mut game, text) {
                Ok(mv) => {
                    if !game.play(mv) {
                        return Err("move rejected".into());
                    }
                    redo.clear();
                    changed = true;
                }
                Err(e) => send(&e),
            },
        }
    }
}
