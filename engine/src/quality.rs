//! Independent live feedback. Never consulted by the playing procedure.
use crate::board::Board;
use crate::search::{mate_in, Limits, Searcher};

const DEPTH: u32 = 3;

fn value(score: i32) -> i32 {
    if mate_in(score).is_some() {
        score.signum() * 1300
    } else {
        score.clamp(-1000, 1000)
    }
}

fn classify(best: i32, played: i32, depth: u32) -> Option<(&'static str, i32)> {
    // A legal root move cannot have a zero-distance mate score.
    if depth < 3
        || played > best
        || [best, played]
            .into_iter()
            .any(|score| score.unsigned_abs() >= crate::search::MATE as u32)
    {
        return None;
    }
    let loss = value(best) - value(played);
    let label = match loss {
        _ if played == best => "Best",
        0..=10 => "Excellent",
        11..=30 => "Good",
        31..=79 => "Inaccuracy",
        80..=199 => "Mistake",
        _ => "Blunder",
    };
    Some((label, loss))
}

// Narrow sacrifice proof: every legal reply captures the offered piece,
// and each resulting position has a legal checkmate in one.
fn forced_sacrifice(board: &Board, played: crate::Move) -> bool {
    use crate::types::{BISHOP, KNIGHT, NO_PIECE, QUEEN, ROOK};
    if !matches!(
        board.mailbox[played.from()] as usize % 6,
        KNIGHT | BISHOP | ROOK | QUEEN
    ) || board.captured(played) != NO_PIECE
    {
        return false;
    }
    let mut child = board.clone();
    child.make(played);
    let replies = child.legal_moves();
    !replies.is_empty()
        && replies.into_iter().all(|reply| {
            if reply.to() != played.to() {
                return false;
            }
            let mut next = child.clone();
            next.make(reply);
            next.legal_moves().into_iter().any(|m| {
                next.make(m);
                let mate = next.in_check() && next.legal_moves().is_empty();
                next.unmake();
                mate
            })
        })
}

// The best line must actually give up material on the destination square.
// SEE rules out swaps and immediate recaptures. The legal reply check
// distinguishes a forced sacrifice from an offer the opponent can decline.
fn compensated_offer(
    board: &Board,
    played: crate::Move,
    pv: &[crate::Move],
) -> Option<&'static str> {
    use crate::types::{BISHOP, KNIGHT, QUEEN, ROOK};
    let reply = *pv.get(1)?;
    if reply.to() != played.to()
        || !matches!(
            board.mailbox[played.from()] as usize % 6,
            KNIGHT | BISHOP | ROOK | QUEEN
        )
        || board.see_ge(played, -149)
    {
        return None;
    }
    let mut child = board.clone();
    child.make(played);
    let replies = child.legal_moves();
    if !replies.contains(&reply) {
        return None;
    }
    if replies.iter().all(|m| m.to() == played.to()) {
        Some("sacrifice")
    } else {
        Some("offer")
    }
}

fn only_save(score: i32, best_alternative: i32) -> bool {
    score >= 0 && best_alternative < 0 && mate_in(best_alternative).is_some()
}

// Commentary evidence from the very same root scores as the badge.
// Keep estimated swings separate from a search-proven missed mate.
fn swing(best: i32, played: i32) -> &'static str {
    if mate_in(best).is_some() && best > 0 && played <= 0 {
        "missedMate"
    } else if (best >= 120 && played <= 0) || (best >= 0 && played <= -120) {
        "swing"
    } else {
        ""
    }
}

type Assessment = (&'static str, Option<i32>, &'static str);

pub(crate) fn assess(board: &mut Board, uci: &str) -> Option<Assessment> {
    let played = board.parse_uci(uci)?;
    if crate::book::contains(board, uci) {
        return Some(("Book", None, ""));
    }
    let moves = board.legal_moves();
    if moves.len() < 2 {
        return None;
    }
    // Full-window root scores already face the mover, including Black. No
    // clock, node cutoff, style bias or comparison with a different depth.
    let mut search = Searcher::new(&Limits::depth(DEPTH));
    let (score, pv) = search.score_of(board, played, DEPTH);
    let alternative = moves
        .into_iter()
        .filter(|&m| m != played)
        .map(|m| search.score_of(board, m, DEPTH).0)
        .max()?;
    if score >= alternative && mate_in(score) == Some(2) && forced_sacrifice(board, played) {
        let label = if board.mailbox[played.from()] as usize % 6 == crate::types::QUEEN {
            "Brilliant"
        } else {
            "Best"
        };
        return Some((label, Some(0), "sacrifice"));
    }
    // A speculative hang or a losing move is never a sacrifice call.
    if score >= 0 && score >= alternative {
        if let Some(moment) = compensated_offer(board, played, &pv) {
            let label = if only_save(score, alternative) {
                "Great"
            } else {
                "Best"
            };
            return Some((label, Some(0), moment));
        }
    }
    // Only move avoiding a proven forced mate while holding at least equality.
    if only_save(score, alternative) {
        return Some(("Great", Some(0), ""));
    }
    let (label, loss) = classify(score.max(alternative), score, DEPTH)?;
    Some((label, Some(loss), swing(score.max(alternative), score)))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn contract() {
        for (loss, expected) in [
            (0, "Best"),
            (1, "Excellent"),
            (10, "Excellent"),
            (11, "Good"),
            (30, "Good"),
            (31, "Inaccuracy"),
            (79, "Inaccuracy"),
            (80, "Mistake"),
            (199, "Mistake"),
            (200, "Blunder"),
        ] {
            assert_eq!(classify(0, -loss, 3), Some((expected, loss)));
        }
        assert_eq!(classify(0, 1, 3), None);
        assert_eq!(classify(0, 0, 2), None);
        assert_eq!(classify(1500, 1100, 3), Some(("Excellent", 0)));
        assert_eq!(classify(-1100, -1500, 3), Some(("Excellent", 0)));
        assert_eq!(
            classify(crate::search::MATE - 5, 900, 3),
            Some(("Blunder", 400))
        );
        assert_eq!(
            classify(0, 3 - crate::search::MATE, 3),
            Some(("Blunder", 1300))
        );
    }

    #[test]
    fn web_mate_and_black_root_fixtures() {
        use crate::search::MATE;
        assert_eq!(classify(MATE - 5, MATE - 7, 3), Some(("Excellent", 0)));
        assert_eq!(classify(MATE, 0, 3), None);
        assert_eq!(classify(0, -MATE, 3), None);
        assert_eq!(classify(50, -30, 5), Some(("Mistake", 80)));
        assert!(only_save(0, 4 - MATE));
        assert!(!only_save(-1, 4 - MATE));
        assert!(!only_save(0, -900));
    }

    #[test]
    fn smothered_mate() {
        let mut b = Board::from_position_command("fen 5r1k/6pp/7N/3Q4/8/8/8/K7 w - - 0 1").unwrap();
        assert_eq!(
            assess(&mut b, "d5g8"),
            Some(("Brilliant", Some(0), "sacrifice"))
        );
    }

    #[test]
    fn commentary_evidence() {
        assert_eq!(swing(130, 20), "");
        assert_eq!(swing(120, 0), "swing");
        assert_eq!(swing(0, -120), "swing");
        assert_eq!(swing(crate::search::MATE - 1, 0), "missedMate");
        let mut b = Board::from_position_command("fen 4Nr1k/6Rp/7N/8/8/8/8/K7 w - - 0 1").unwrap();
        assert_eq!(assess(&mut b, "g7g8"), Some(("Best", Some(0), "sacrifice")));
        let quiet = b.parse_uci("g7g6").unwrap();
        assert!(!forced_sacrifice(&b, quiet));
    }

    #[test]
    fn rook_deflection_for_fork() {
        // Rxc8+ Kxc8 forces the king onto a fork square. The payoff is
        // Nd6+ winning the queen. Trading rooks instead is routine.
        for (piece, expected) in [("b", "sacrifice"), ("r", "")] {
            let fen = format!("fen 1k{piece}5/5q2/1K6/8/4N3/8/8/2R5 w - - 0 1");
            let mut board = Board::from_position_command(&fen).unwrap();
            let played = board.parse_uci("c1c8").unwrap();
            let (score, _) =
                Searcher::new(&Limits::depth(DEPTH)).score_of(&mut board, played, DEPTH);
            assert_eq!(mate_in(score), None);
            let result = assess(&mut board, "c1c8").unwrap();
            assert_eq!(result.2, expected, "{result:?} {score}");
        }
        let mut optional =
            Board::from_position_command("fen 1kb4R/5q2/2K5/8/4N3/8/8/8 w - - 0 1").unwrap();
        let offer = assess(&mut optional, "h8c8").unwrap();
        assert_eq!(offer.2, "offer", "{offer:?}");
        let mut hang =
            Board::from_position_command("fen 1kb5/8/1K6/8/8/8/8/2R5 w - - 0 1").unwrap();
        assert_ne!(assess(&mut hang, "c1c8").unwrap().2, "sacrifice");
    }

    #[test]
    fn black_mate_and_book() {
        let mut start = Board::from_position_command("startpos").unwrap();
        assert_eq!(assess(&mut start, "e2e5"), None);
        assert_eq!(assess(&mut start, "e2e4"), Some(("Book", None, "")));
        let mut b = Board::from_position_command("fen 7k/8/8/8/8/5q2/6r1/7K b - - 0 1").unwrap();
        assert_eq!(assess(&mut b, "f3f1"), Some(("Best", Some(0), "")));
    }
}
