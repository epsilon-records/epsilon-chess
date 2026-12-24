//! The Swift procedure tests, ported: decisions and explanations in positions with a clear
//! idea.
//!
//! They use a fixed depth so that results do not depend on machine speed.

use epsilon_engine::procedure::{
    format_evaluation, ProcedureEngine, ProcedureLimits, Source, Step,
};
use epsilon_engine::search::MATE;
use epsilon_engine::types::{parse_square, Move};
use epsilon_engine::{Board, START_FEN};

/// An engine with the depth used by most tests.
fn engine() -> ProcedureEngine {
    ProcedureEngine::new(ProcedureLimits::fixed(4))
}

/// The decision for a FEN.
fn decide(fen: &str) -> epsilon_engine::procedure::Decision {
    engine()
        .decide(&Board::from_fen(fen).unwrap())
        .expect("a decision")
}

/// Parses a UCI move that has to be legal.
fn mv(b: &mut Board, uci: &str) -> Move {
    b.parse_uci(uci)
        .unwrap_or_else(|| panic!("{uci} not legal"))
}

/// The text of all notes, joined by spaces.
fn notes(d: &epsilon_engine::procedure::Decision) -> String {
    d.notes
        .iter()
        .map(|n| n.text.as_str())
        .collect::<Vec<_>>()
        .join(" ")
}

/// Without tactics the note says "quiet" and claims no tempo.
#[test]
fn quiet_move() {
    let d = decide(START_FEN);
    assert_eq!(d.source, Source::Quiet);
    let text = notes(&d);
    assert!(text.contains("This is a quiet move."));
    assert!(!text.contains("This is a check.") && !text.contains("tempo"));
}

#[test]
fn plays_mate_in_one() {
    let d = decide("6k1/5ppp/8/8/8/8/5PPP/R5K1 w - - 0 1");
    assert_eq!(d.san, "Ra8#");
    assert_eq!(d.source, Source::Checkmate);
    assert!(!notes(&d).contains("tempo"));
}

/// Nc7+ attacks the king and the rook.
#[test]
fn finds_knight_fork() {
    let d = decide("r3k3/8/8/3N4/8/8/8/4K3 w - - 0 1");
    assert_eq!(d.san, "Nc7+");
    assert_eq!(d.source, Source::Fork);
    let text = notes(&d);
    assert!(text.contains("This is a check."));
    assert!(text.contains("This gains a tempo through check."));
    assert!(!text.contains("tempo through attack"));
}

#[test]
fn takes_undefended_material() {
    let d = decide("4k3/8/8/3r4/8/8/8/3QK3 w - - 0 1");
    assert_eq!(d.san, "Qxd5");
    assert!(!notes(&d).contains("tempo through attack"));
}

#[test]
fn procedure_uses_least_valuable_unit() {
    // The procedure takes with the pawn. The search may prefer another winning move (Qh5+
    // also wins the knight); then the explanation still names the procedure's choice.
    let d = decide("4k3/8/8/3n4/4P3/8/8/3QK3 w - - 0 1");
    if d.san != "exd5" {
        let v = &d
            .notes
            .iter()
            .find(|n| n.step == Step::Verification)
            .unwrap()
            .text;
        assert!(v.contains("first choice was exd5"), "{v}");
    }
}

#[test]
fn search_overrules_the_procedure_and_says_so() {
    // Smothered mate: the procedure would not sacrifice the queen, the search plays Qg8+.
    // Step 7 names the procedure's choice and compares both evaluations.
    let d = decide("5r1k/6pp/7N/3Q4/8/8/8/6K1 w - - 0 1");
    assert_eq!(d.san, "Qg8+");
    let v = &d
        .notes
        .iter()
        .find(|n| n.step == Step::Verification)
        .unwrap()
        .text;
    let compare = v
        .split("The procedure's first choice was ")
        .nth(1)
        .expect(v);
    let (first, rest) = compare.split_once(" (").expect(v);
    assert_ne!(first, "Qg8+", "{v}");
    assert!(
        rest.contains("); the search prefers Qg8+ (mate in 2)."),
        "{v}"
    );
}

/// Several queen moves lose the queen to the pawn on c5.
#[test]
fn verification_avoids_hanging_the_queen() {
    let b = Board::from_fen("4k3/8/8/2p5/8/8/8/3QK3 w - - 0 1").unwrap();
    let d = engine().decide(&b).unwrap();
    assert!(
        b.after(d.mv).threats_against(0).is_empty(),
        "{} leaves material en prise",
        d.san
    );
}

/// The pawn on e5 attacks the knight.
#[test]
fn defends_attacked_piece() {
    let b = Board::from_fen("4k3/8/8/4p3/3N4/8/8/4K3 w - - 0 1").unwrap();
    let d = engine().decide(&b).unwrap();
    assert!(
        b.after(d.mv).threats_against(0).is_empty(),
        "{} leaves the knight en prise",
        d.san
    );
}

/// Protecting the pawn carelessly takes the last move from the black king.
#[test]
fn avoids_stalemating_a_won_ending() {
    let b = Board::from_fen("8/k1P5/2K5/8/8/8/8/8 w - - 0 1").unwrap();
    let d = engine().decide(&b).unwrap();
    assert!(b.after(d.mv).has_legal_move(), "{} stalemates", d.san);
    assert_ne!(d.source, Source::Stalemate);
}

/// After d5+ the pawn attacks king and rook, but either could take it.
#[test]
fn ignores_fork_when_forker_can_be_taken() {
    assert_ne!(decide("8/8/2r1k3/8/3P4/8/8/7K w - - 0 1").san, "d5+");
}

/// The pawn that advances two squares can be captured in passing.
#[test]
fn verification_sees_en_passant() {
    let mut b = Board::from_fen("4k3/8/8/8/3p4/8/4P3/4K3 w - - 0 1").unwrap();
    let e4 = mv(&mut b, "e2e4");
    assert_eq!(engine().risk_of(&b, e4), Some(100));
    assert_ne!(engine().decide(&b).unwrap().san, "e4");
}

/// The attack note never ends without a description.
#[test]
fn promotion_note_is_descriptive() {
    let d = decide("8/4P3/8/8/8/8/k7/6K1 w - - 0 1");
    let attack = d.notes.iter().find(|n| n.step == Step::Attack).unwrap();
    assert!(!attack.text.ends_with(": ."), "{}", attack.text);
}

/// A position in which White attacks a knight with a pawn and the other knight is loose.
const BE6_FEN: &str = "r1bqkb1r/pp2pppp/2np4/3P4/4n3/2P5/PP3PPP/RNBQKBNR b KQkq - 0 5";

/// Black avoids both a second piece attacked by the pawn and a check that wins a knight.
#[test]
fn does_not_walk_a_second_piece_into_a_pawn_fork() {
    let b = Board::from_fen(BE6_FEN).unwrap();
    let d = engine().decide(&b).unwrap();
    assert_ne!(d.san, "Be6");
    assert_ne!(
        d.mv.from(),
        parse_square("c6").unwrap(),
        "{} runs into Qa4+",
        d.san
    );
    assert!(engine().risk_of(&b, d.mv).unwrap() <= 200, "{}", d.san);
    let defense = &d
        .notes
        .iter()
        .find(|n| n.step == Step::Defense)
        .unwrap()
        .text;
    assert!(
        defense.contains("Moving the knight from c6 fails"),
        "{defense}"
    );
}

/// Two losses add up here: the moved bishop and the knight already attacked.
#[test]
fn counts_a_piece_moved_en_prise_on_top_of_what_hangs() {
    let mut b = Board::from_fen(BE6_FEN).unwrap();
    let be6 = mv(&mut b, "c8e6");
    assert_eq!(engine().risk_of(&b, be6), Some(400));
}

#[test]
fn finds_smothered_mate_by_queen_sacrifice() {
    let d = decide("5r1k/6pp/7N/3Q4/8/8/8/6K1 w - - 0 1");
    assert_eq!(d.san, "Qg8+");
    assert_eq!(d.source, Source::Checkmate);
    let text = notes(&d);
    assert!(text.contains("This is a check."));
    assert!(!text.contains("tempo"), "{text}");
    assert_eq!(d.line, "Qg8+ Rxg8 Nf7#");
    assert_eq!(d.evaluation.as_deref(), Some("mate in 2"));
    // The procedure would not sacrifice the queen; step 7 says so.
    let v = &d
        .notes
        .iter()
        .find(|n| n.step == Step::Verification)
        .unwrap()
        .text;
    assert!(v.contains("The procedure's first choice was"), "{v}");
}

/// The first move gives no check, so the main search has to find this mate.
#[test]
fn finds_quiet_mate_in_two() {
    let d = decide("7k/8/5K2/8/8/8/8/6R1 w - - 0 1");
    assert_eq!(d.san, "Kf7");
    assert_eq!(d.evaluation.as_deref(), Some("mate in 2"));
}

#[test]
fn finds_quiet_rook_mate_in_two() {
    let d = decide("6k1/8/5K2/8/8/8/8/1R6 w - - 0 1");
    assert_eq!(d.san, "Rh1");
    assert_eq!(d.evaluation.as_deref(), Some("mate in 2"));
}

/// Either move order is accepted.
#[test]
fn finds_two_move_combination() {
    let d = decide("3r2k1/p2b1p1p/1p6/8/4N3/8/5PPP/3R2K1 w - - 0 1");
    assert!(["Rxd7", "Nf6+"].contains(&d.san.as_str()), "{}", d.san);
    assert!(!d.line.is_empty());
}

#[test]
fn prefers_mate_in_one_to_longer_mates() {
    let d = decide("6k1/5ppp/8/8/8/8/r4PPP/3QR1K1 w - - 0 1");
    assert!(["Re8#", "Qd8#"].contains(&d.san.as_str()), "{}", d.san);
}

/// Scores in pawns, and mate distances converted from plies to moves.
#[test]
fn evaluation_formatting() {
    assert_eq!(format_evaluation(140), "+1.4");
    assert_eq!(format_evaluation(-30), "-0.3");
    assert_eq!(format_evaluation(MATE - 3), "mate in 2");
    assert_eq!(format_evaluation(-(MATE - 4)), "mated in 2");
}

#[test]
fn explains_all_seven_steps() {
    let d = decide(START_FEN);
    let steps: Vec<Step> = d.notes.iter().map(|n| n.step).collect();
    assert_eq!(steps, Step::ALL);
}

/// The engine accepts when worse, and declines when better or early in the game.
#[test]
fn draw_offers() {
    let e = ProcedureEngine::new(ProcedureLimits::fixed(3));
    // Black (the engine) has a bare king against king and queen: accepts.
    assert!(e.accepts_draw(
        &Board::from_fen("4k3/8/8/8/8/8/8/3QK3 w - - 0 40").unwrap(),
        1,
        5
    ));
    // Black is a queen up: declines.
    assert!(!e.accepts_draw(
        &Board::from_fen("3qk3/8/8/8/8/8/8/4K3 w - - 0 40").unwrap(),
        1,
        5
    ));
    // Level on move 1: declines.
    let mut b = Board::start();
    let m = b.parse_uci("e2e4").unwrap();
    b.make(m);
    assert!(!e.accepts_draw(&b, 0, 5));
}

/// Styles repeat their choice, and all of them stay legal.
#[test]
fn playing_style_profiles_are_bounded_and_repeatable() {
    use epsilon_engine::procedure::PlayingStyle;
    assert_eq!(PlayingStyle::Balanced.search_multipv(), 1);
    assert_eq!(PlayingStyle::Tactical.search_multipv(), 4);
    assert_eq!(PlayingStyle::Positional.search_multipv(), 4);
    assert_eq!(PlayingStyle::BeginnerFriendly.search_multipv(), 4);
    assert_eq!(PlayingStyle::Balanced.skill_level(), 20);
    assert!(PlayingStyle::BeginnerFriendly.skill_level() < PlayingStyle::Balanced.skill_level());
    assert_eq!(PlayingStyle::from_code(99), PlayingStyle::Balanced);
    let mut board = Board::start();
    for style in PlayingStyle::ALL {
        let mut limits = ProcedureLimits::fixed(4);
        limits.style = style;
        let first = ProcedureEngine::new(limits)
            .decide(&board)
            .expect("first decision");
        let second = ProcedureEngine::new(limits)
            .decide(&board)
            .expect("repeat decision");
        assert!(
            board.legal_moves().contains(&first.mv),
            "{style:?} returned an illegal move"
        );
        assert_eq!(
            first.mv, second.mv,
            "{style:?} must be deterministic for the same position"
        );
    }
}

/// Lower targets play measurably worse, judged by a separate search over ten openings.
#[test]
fn lower_elo_chooses_weaker_moves_across_openings() {
    use epsilon_engine::search::{Limits, Searcher};
    let mut totals = [0; 2];
    for moves in [
        "e2e4",
        "d2d4",
        "c2c4",
        "g1f3",
        "e2e4 e7e5",
        "e2e4 c7c5",
        "d2d4 d7d5",
        "e2e4 e7e6",
        "d2d4 g8f6",
        "c2c4 e7e5",
    ] {
        let mut board = Board::from_position_command(&format!("startpos moves {moves}")).unwrap();
        for (i, elo) in [1000, 2400].into_iter().enumerate() {
            let choice = engine().with_elo(elo).decide(&board).unwrap();
            let mut judge = Searcher::new(&Limits::depth(5));
            totals[i] += judge.score_of(&mut board, choice.mv, 5).0;
        }
    }
    eprintln!("Summed depth-5 scores for 1000 and 2400: {totals:?}");
    assert!(totals[0] < totals[1]);
}

/// A developing move that also attacks a pawn is described as a tempo gain.
#[test]
fn developing_attack() {
    let d = decide("4k3/8/8/4p3/8/8/8/4K1N1 w - - 0 2");
    assert_eq!(d.san, "Nf3");
    let text = notes(&d);
    assert!(text.contains("This gains a tempo through attack."));
    assert!(!text.contains("This is a quiet move."));
}

/// The cutoff interrupts a search that has no other limit, and changes nothing about one that
/// ends sooner.
#[test]
fn cutoff_interrupts_only_unfinished_searches() {
    use std::time::{Duration, Instant};
    let board =
        Board::from_fen("r1bq1rk1/pp2bppp/2n1pn2/2pp4/3P1B2/2PBPN2/PP1N1PPP/R2QK2R w KQ - 0 8")
            .unwrap();
    let decide = |depth, cutoff| {
        let limits = ProcedureLimits {
            cutoff,
            ..ProcedureLimits::fixed(depth)
        };
        ProcedureEngine::new(limits).decide(&board).unwrap()
    };
    let started = Instant::now();
    decide(64, Some(Duration::from_millis(50)));
    assert!(started.elapsed() < Duration::from_secs(5));
    let summary = decide(4, None).summary;
    assert_eq!(decide(4, Some(Duration::from_secs(600))).summary, summary);
}
