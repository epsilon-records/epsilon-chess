//! A game from its starting position: moves, undo, and every way a game can end.
//!
//! [`Game`] is the record behind the app and the API. It stores a board after every move, so
//! undo and repetition counts are simple lookups. The rules distinguish draws that happen by
//! themselves (stalemate, dead position, fivefold repetition, 75 moves) from draws a player has
//! to claim (threefold repetition, 50 moves), and so does this module.

use crate::board::Board;
use crate::rules::COLOR_NAMES;
use crate::types::*;

/// How a game ended. `winner` is a color index.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum GameResult {
    /// The side to move is in check and has no legal move.
    Checkmate {
        /// The winning color, 0 for White and 1 for Black.
        winner: usize,
    },
    /// The side to move has no legal move but is not in check.
    Stalemate,
    /// Claimed after 50 moves by each side without a capture or pawn move.
    FiftyMoveRule,
    /// Claimed after the same position occurred three times.
    ThreefoldRepetition,
    /// Automatic after the same position occurred five times.
    FivefoldRepetition,
    /// Automatic after 75 moves by each side without a capture or pawn move.
    SeventyFiveMoveRule,
    /// Automatic: neither side can possibly mate.
    InsufficientMaterial,
    /// One side resigned.
    Resignation {
        /// The winning color, 0 for White and 1 for Black.
        winner: usize,
    },
    /// One side resigned, but the other cannot checkmate, so the game is drawn.
    ResignationWithInsufficientMaterial,
    /// Both players agreed to a draw.
    DrawAgreed,
    /// One side ran out of time.
    TimeForfeit {
        /// The winning color, 0 for White and 1 for Black.
        winner: usize,
    },
    /// A flag fell, but the other side cannot checkmate.
    TimeoutWithInsufficientMaterial,
    /// Imported score with no known cause. `None` means a draw.
    Recorded {
        /// The winning color, or `None` for a recorded draw.
        winner: Option<usize>,
    },
}

impl GameResult {
    /// Stable identifier used in JSON. The app and API clients match on it, so it must not
    /// change.
    pub fn key(self) -> &'static str {
        match self {
            GameResult::Checkmate { .. } => "checkmate",
            GameResult::Stalemate => "stalemate",
            GameResult::FiftyMoveRule => "fiftyMoveRule",
            GameResult::ThreefoldRepetition => "threefoldRepetition",
            GameResult::FivefoldRepetition => "fivefoldRepetition",
            GameResult::SeventyFiveMoveRule => "seventyFiveMoveRule",
            GameResult::InsufficientMaterial => "insufficientMaterial",
            GameResult::Resignation { .. } => "resignation",
            GameResult::ResignationWithInsufficientMaterial => {
                "resignationWithInsufficientMaterial"
            }
            GameResult::DrawAgreed => "drawAgreed",
            GameResult::TimeForfeit { .. } => "timeForfeit",
            GameResult::TimeoutWithInsufficientMaterial => "timeoutWithInsufficientMaterial",
            GameResult::Recorded { .. } => "recorded",
        }
    }

    /// The winning color, or `None` for a draw.
    pub fn winner(self) -> Option<usize> {
        match self {
            GameResult::Checkmate { winner }
            | GameResult::Resignation { winner }
            | GameResult::TimeForfeit { winner } => Some(winner),
            GameResult::Recorded { winner } => winner,
            _ => None,
        }
    }

    /// One sentence for display.
    pub fn description(self) -> String {
        match self {
            GameResult::Checkmate { winner } => format!("Checkmate. {} wins.", COLOR_NAMES[winner]),
            GameResult::Stalemate => "Draw by stalemate.".into(),
            GameResult::FiftyMoveRule => "Draw by the fifty-move rule.".into(),
            GameResult::ThreefoldRepetition => "Draw by threefold repetition.".into(),
            GameResult::FivefoldRepetition => "Draw by fivefold repetition.".into(),
            GameResult::SeventyFiveMoveRule => "Draw by the seventy-five-move rule.".into(),
            GameResult::InsufficientMaterial => "Draw by insufficient material.".into(),
            GameResult::Resignation { winner } => {
                format!(
                    "{} resigns. {} wins.",
                    COLOR_NAMES[1 - winner],
                    COLOR_NAMES[winner]
                )
            }
            GameResult::ResignationWithInsufficientMaterial => {
                "Draw after resignation. The opponent cannot checkmate.".into()
            }
            GameResult::DrawAgreed => "Draw by agreement.".into(),
            GameResult::Recorded { winner: Some(side) } => format!("{} wins.", COLOR_NAMES[side]),
            GameResult::Recorded { winner: None } => "Draw.".into(),
            GameResult::TimeForfeit { winner } => {
                format!(
                    "{} lost on time. {} wins.",
                    COLOR_NAMES[1 - winner],
                    COLOR_NAMES[winner]
                )
            }
            GameResult::TimeoutWithInsufficientMaterial => {
                "Draw: time ran out, but the opponent cannot checkmate.".into()
            }
        }
    }
}

/// A game in progress or finished, with its full history.
///
/// `positions` and `keys` always hold one more entry than `moves` and `sans`.
#[derive(Clone)]
pub struct Game {
    /// The FEN as given, which `position_command` repeats verbatim.
    start_fen: String,
    /// `positions[0]` is the start; `positions[i]` follows `moves[i - 1]`.
    positions: Vec<Board>,
    /// Repetition key of each position.
    keys: Vec<String>,
    /// The moves played.
    pub moves: Vec<Move>,
    /// The same moves in standard algebraic notation.
    pub sans: Vec<String>,
    /// A result decided off the board, including a successful claim.
    pub adjudication: Option<GameResult>,
}

impl Game {
    /// Starts a game from a FEN, or returns `None` if it cannot be parsed or its position is
    /// impossible. [`crate::validate_fen`] gives the reason.
    pub fn new(fen: &str) -> Option<Game> {
        let mut b = crate::setup::playable(fen).ok()?;
        let key = b.repetition_key();
        Some(Game {
            start_fen: fen.to_string(),
            positions: vec![b],
            keys: vec![key],
            moves: vec![],
            sans: vec![],
            adjudication: None,
        })
    }

    /// The position on the board now.
    pub fn current(&self) -> &Board {
        self.positions.last().unwrap()
    }

    /// The current position, mutable because move generation makes and unmakes moves in place.
    /// Callers must leave it as they found it.
    pub fn current_mut(&mut self) -> &mut Board {
        self.positions.last_mut().unwrap()
    }

    /// Plays `m` if it is legal and the game is not over. Returns whether it was played.
    pub fn play(&mut self, m: Move) -> bool {
        if self.result().is_some() || !self.current_mut().legal_moves().contains(&m) {
            return false;
        }
        let san = self.current_mut().san(m);
        let mut next = self.current().clone();
        // `play` rather than `make`, so the board keeps earlier hashes for repetition
        // detection.
        next.play(m);
        self.keys.push(next.repetition_key());
        self.positions.push(next);
        self.moves.push(m);
        self.sans.push(san);
        true
    }

    /// Plays a move given in UCI notation, such as "e2e4". Returns whether it was played.
    pub fn play_uci(&mut self, uci: &str) -> bool {
        match self.current_mut().parse_uci(uci) {
            Some(m) => self.play(m),
            None => false,
        }
    }

    /// Records a PGN score ("1-0", "0-1" or "1/2-1/2") without inferring a resignation,
    /// agreement or flag. Returns whether it was accepted.
    pub fn record_score(&mut self, score: &str) -> bool {
        if self.result().is_some() {
            return false;
        }
        let winner = match score {
            "1-0" => Some(WHITE),
            "0-1" => Some(BLACK),
            "1/2-1/2" => None,
            _ => return false,
        };
        self.adjudication = Some(GameResult::Recorded { winner });
        true
    }

    /// `color` resigns. The result is a draw if the opponent could never checkmate. Does
    /// nothing if the game is over.
    pub fn resign(&mut self, color: usize) {
        if self.result().is_none() {
            self.adjudication = Some(if self.current().has_mating_material(1 - color) {
                GameResult::Resignation { winner: 1 - color }
            } else {
                GameResult::ResignationWithInsufficientMaterial
            });
        }
    }

    /// How often a position has occurred in the game so far.
    fn occurrences(&self, key: &str) -> usize {
        self.keys.iter().filter(|k| *k == key).count()
    }

    /// The draw that the player to move may claim, if any, under FIDE Laws of Chess articles
    /// 9.2 and 9.3.
    ///
    /// A player may claim on the current position, or on the one that an `intended` move would
    /// produce. The intended move contributes one hypothetical occurrence and is never appended
    /// to the game.
    fn claim_reason(&self, intended: Option<Move>) -> Option<GameResult> {
        let (halfmove, count) = if let Some(m) = intended {
            let mut next = self.current().clone();
            next.play(m);
            (next.halfmove, self.occurrences(&next.repetition_key()) + 1)
        } else {
            (
                self.current().halfmove,
                self.occurrences(self.keys.last().unwrap()),
            )
        };
        // The clock counts plies, so 100 means 50 moves by each side.
        if halfmove >= 100 {
            Some(GameResult::FiftyMoveRule)
        } else if count >= 3 {
            Some(GameResult::ThreefoldRepetition)
        } else {
            None
        }
    }

    /// Every draw claim available now: `None` for the current position, or the move to be
    /// declared.
    ///
    /// The caller supplies legal moves from the current unfinished position.
    pub(crate) fn draw_claims(&self, legal: &[Move]) -> Vec<(Option<Move>, GameResult)> {
        let mut claims = Vec::new();
        if let Some(reason) = self.claim_reason(None) {
            claims.push((None, reason));
        }
        // Testing each move is slow, so first rule out the impossible. Two returns to a
        // position take at least eight plies, and no pawn move or capture can occur between
        // identical positions.
        if self.current().halfmove >= 99 || (self.moves.len() >= 7 && self.current().halfmove >= 7)
        {
            for &m in legal {
                if let Some(reason) = self.claim_reason(Some(m)) {
                    claims.push((Some(m), reason));
                }
            }
        }
        claims
    }

    /// Claims a draw, on the current position or with an `intended` UCI move. Returns whether
    /// the claim was correct.
    ///
    /// The claim is validated again here, even if the UI previously offered it.
    pub fn claim_draw(&mut self, intended: Option<&str>) -> bool {
        if self.result().is_some() {
            return false;
        }
        let mv = match intended {
            Some(uci) => match self.current_mut().parse_uci(uci) {
                Some(m) => Some(m),
                None => return false,
            },
            None => None,
        };
        self.adjudication = self.claim_reason(mv);
        self.adjudication.is_some()
    }

    /// Ends the game as a draw by agreement. Does nothing if it is already over.
    pub fn agree_draw(&mut self) {
        if self.result().is_none() {
            self.adjudication = Some(GameResult::DrawAgreed);
        }
    }

    /// `color` ran out of time: it loses unless the opponent has no way to checkmate.
    pub fn flag_fell(&mut self, color: usize) {
        if self.result().is_none() {
            self.adjudication = Some(if self.current().has_mating_material(1 - color) {
                GameResult::TimeForfeit { winner: 1 - color }
            } else {
                GameResult::TimeoutWithInsufficientMaterial
            });
        }
    }

    /// Takes back the last move, or first an off-board result.
    pub fn undo(&mut self) {
        if self.adjudication.take().is_some() {
            return;
        }
        if self.moves.pop().is_some() {
            self.sans.pop();
            self.positions.pop();
            self.keys.pop();
        }
    }

    /// The result, or `None` while the game goes on. It includes automatic draws but not draws
    /// that are merely claimable.
    pub fn result(&self) -> Option<GameResult> {
        if let Some(a) = self.adjudication {
            return Some(a);
        }
        // The order matters: checkmate on the last allowed move beats the 75-move rule.
        let mut b = self.current().clone();
        if !b.has_legal_move() {
            return Some(if b.in_check() {
                GameResult::Checkmate { winner: 1 - b.side }
            } else {
                GameResult::Stalemate
            });
        }
        if b.halfmove >= 150 {
            return Some(GameResult::SeventyFiveMoveRule);
        }
        if b.has_insufficient_material() {
            return Some(GameResult::InsufficientMaterial);
        }
        let key = self.keys.last().unwrap();
        if self.occurrences(key) >= 5 {
            return Some(GameResult::FivefoldRepetition);
        }
        None
    }

    /// The most specific named opening the game has passed through (ECO code, name), which is
    /// the latest position with a name.
    pub fn opening(&self) -> Option<(&'static str, &'static str)> {
        self.keys
            .iter()
            .rev()
            .find_map(|k| crate::book::opening_name(k))
    }

    /// The game as a UCI position command body: "fen \<start\> moves e2e4 …".
    pub fn position_command(&self) -> String {
        let mut s = format!("fen {}", self.start_fen);
        if !self.moves.is_empty() {
            s.push_str(" moves");
            for m in &self.moves {
                s.push(' ');
                s.push_str(&m.uci());
            }
        }
        s
    }
}

impl Board {
    /// A board from a UCI position command body: "startpos \[moves …\]" or "fen \<fen\> \[moves
    /// …\]". The moves become game history, so repetitions are seen.
    ///
    /// Returns `None` if the FEN cannot be parsed, its position is impossible or any move is
    /// illegal. [`Board::parse_position_command`] also gives the reason.
    pub fn from_position_command(text: &str) -> Option<Board> {
        Board::parse_position_command(text).ok()
    }

    /// [`Board::from_position_command`] with an explanation when the command is refused.
    ///
    /// # Errors
    ///
    /// Returns the reason in words, on one line.
    pub fn parse_position_command(text: &str) -> Result<Board, String> {
        let tokens: Vec<&str> = text.split_whitespace().collect();
        let mut i;
        let mut board = match tokens.first() {
            Some(&"startpos") => {
                i = 1;
                Board::start()
            }
            Some(&"fen") => {
                i = 1;
                let start = i;
                // A FEN contains spaces, so it extends to the "moves" keyword or the end.
                while i < tokens.len() && tokens[i] != "moves" {
                    i += 1;
                }
                crate::setup::playable(&tokens[start..i].join(" "))?
            }
            _ => return Err("expected startpos or fen".into()),
        };
        if tokens.get(i) == Some(&"moves") {
            for text in &tokens[i + 1..] {
                let m = board
                    .parse_uci(text)
                    .ok_or_else(|| format!("illegal move '{text}'"))?;
                board.play(m);
            }
        }
        Ok(board)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Mates that need the opponent's cooperation still count as possible, as the rules demand.
    #[test]
    fn cooperative_mates_count_for_flags_and_resignations() {
        for (fen, line) in [
            ("k1n5/2K5/8/3N4/8/8/8/8 b - - 0 1", ["c8a7", "d5b6"]),
            ("8/8/8/8/3n4/8/2k5/K1N5 w - - 0 1", ["c1a2", "d4b3"]),
            ("k1n5/2K5/B7/8/8/8/8/8 b - - 0 1", ["c8a7", "a6b7"]),
            ("8/8/8/8/8/b7/2k5/K1N5 w - - 0 1", ["c1a2", "a3b2"]),
        ] {
            let mut game = Game::new(fen).unwrap();
            let loser = game.current().side;
            let winner = 1 - loser;
            let mut witness = game.clone();
            for mv in line {
                assert!(witness.play_uci(mv), "{fen} {mv}");
            }
            assert_eq!(witness.result(), Some(GameResult::Checkmate { winner }));
            game.flag_fell(loser);
            assert_eq!(game.result(), Some(GameResult::TimeForfeit { winner }));
            game.undo();
            game.resign(loser);
            assert_eq!(game.result(), Some(GameResult::Resignation { winner }));
        }
    }

    /// Resigning or losing on time against a bare king is a draw.
    #[test]
    fn resignation_cannot_award_a_bare_king_a_win() {
        for fen in [
            "k7/8/8/8/8/8/8/4K2R w - - 0 1",
            "4k2r/8/8/8/8/8/8/K7 b - - 0 1",
        ] {
            let mut game = Game::new(fen).unwrap();
            let side = game.current().side;
            game.resign(side);
            assert_eq!(game.result().unwrap().winner(), None);
            game.undo();
            game.flag_fell(side);
            assert_eq!(
                game.result(),
                Some(GameResult::TimeoutWithInsufficientMaterial)
            );
            game.undo();
            game.resign(1 - side);
            assert_eq!(
                game.result(),
                Some(GameResult::Resignation { winner: side })
            );
        }
    }

    /// Which pieces on either side let a single minor piece deliver mate.
    #[test]
    fn minor_piece_needs_a_compatible_blocker() {
        for (rank, possible) in [
            ("4K2N", false),
            ("Q3K2N", true),
            ("q3K2N", false),
            ("r3K2N", true),
            ("4K2B", false),
            ("r3K2B", false),
            ("1b2K2B", false),
            ("b3K2B", true),
        ] {
            let board = Board::from_fen(&format!("4k3/8/8/8/8/8/8/{rank} w - - 0 1")).unwrap();
            assert_eq!(board.has_mating_material(WHITE), possible, "{rank}");
        }
    }
}

#[cfg(test)]
mod mate_possibility_tests {
    use super::*;

    /// If the only legal move captures the last mating piece, no mate is possible any more.
    #[test]
    fn only_reply_removes_the_last_mating_piece() {
        for (fen, capture) in [
            ("kR6/8/1K6/8/8/8/8/8 b - - 0 1", "a8b8"),
            ("8/8/8/8/8/1k6/8/Kr6 w - - 0 1", "a1b1"),
        ] {
            let mut game = Game::new(fen).unwrap();
            let side = game.current().side;
            let mut witness = game.clone();
            assert_eq!(witness.current().clone().legal_moves().len(), 1);
            assert!(witness.play_uci(capture));
            assert_eq!(witness.result(), Some(GameResult::InsufficientMaterial));
            game.flag_fell(side);
            assert_eq!(
                game.result(),
                Some(GameResult::TimeoutWithInsufficientMaterial)
            );
            game.undo();
            game.resign(side);
            assert_eq!(
                game.result(),
                Some(GameResult::ResignationWithInsufficientMaterial)
            );
        }
        // Move White's king away and Ka7 keeps the rook on the board.
        let escape = Board::from_fen("kR6/8/3K4/8/8/8/8/8 b - - 0 1").unwrap();
        assert!(escape.has_mating_material(WHITE));
    }

    /// A fully locked pawn wall is a draw, but one open file keeps winning chances alive.
    #[test]
    fn sealed_pawn_wall_and_open_file_control() {
        for turn in ["w", "b"] {
            let mut game =
                Game::new(&format!("4k3/8/8/p1p1p1p1/P1P1P1P1/8/8/4K3 {turn} - - 0 1")).unwrap();
            let side = game.current().side;
            assert!(game.current().clone().has_legal_move());
            game.flag_fell(side);
            assert_eq!(
                game.result(),
                Some(GameResult::TimeoutWithInsufficientMaterial)
            );
            game.undo();
            game.resign(side);
            assert_eq!(
                game.result(),
                Some(GameResult::ResignationWithInsufficientMaterial)
            );
            let open =
                Board::from_fen(&format!("4k3/8/8/p1p1p3/P1P1P3/8/8/4K3 {turn} - - 0 1")).unwrap();
            assert!(open.has_mating_material(side));
        }
    }
}
