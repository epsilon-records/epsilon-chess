//! Deterministic two-board bughouse rules. Transport, clocks and authorization belong to the
//! online match service, not this state machine.
//!
//! Bughouse is played by two teams of two on two boards. A piece captured on one board goes to
//! the capturer's partner, who may drop it on an empty square of the other board in place of a
//! move.
//!
//! * Team 0 is A-white/B-black; team 1 is A-black/B-white. Boards A and B are indices 0 and 1,
//!   so the team of a seat is `board ^ color`.
//! * A check that can be answered by a hypothetical drop may wait for a transfer, so it is not
//!   yet checkmate.
//! * Stalemated players may wait for a transfer or timeout.
//! * No standard-chess repetition, insufficient-material or fifty-move draws apply.
//!
//! See `docs/BUGHOUSE.md`.

use crate::board::Board;
use crate::types::{bit, parse_square, square_name, Move, BLACK, KING, NO_PIECE, PAWN};

/// Upper limit on moves and drops in a match, so that a match always ends.
const MAX_ACTIONS: usize = 20_000;
/// Letters of the pieces that can be dropped, in kind order. Kings are never captured.
const DROP_PIECES: &[u8; 5] = b"PNBRQ";

/// How a match ended.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum FinishReason {
    /// A player was mated and no drop could ever help.
    Checkmate,
    /// A player gave up.
    Resignation,
    /// A player ran out of time.
    Timeout,
}

/// The final result of a match.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct Outcome {
    /// Team 0 or 1.
    pub winning_team: usize,
    /// The board on which the match was decided.
    pub board: usize,
    /// What decided it.
    pub reason: FinishReason,
}

/// What one accepted action did.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Transition {
    /// The board acted on.
    pub board: usize,
    /// The color that acted.
    pub color: usize,
    /// The action as given: a UCI move, or a drop such as "N@f3".
    pub action: String,
    /// The receiving board, receiving color, and piece kind, if a piece was captured.
    pub transfer: Option<(usize, usize, usize)>,
    /// Set if this action ended the match.
    pub outcome: Option<Outcome>,
}

/// The state of one match.
#[derive(Clone)]
pub struct Bughouse {
    /// The two positions.
    boards: [Board; 2],
    /// Pieces in hand: `[board][color][kind]`.
    pockets: [[[u8; 5]; 2]; 2],
    /// Squares on each board that hold a promoted pawn, which turns back into a pawn when
    /// captured.
    promoted: [u64; 2],
    /// Accepted actions so far.
    actions: usize,
    /// Set once the match is over.
    outcome: Option<Outcome>,
}

impl Default for Bughouse {
    fn default() -> Self {
        Self::new()
    }
}

/// Legal moves by the ordinary rules, without drops. It uses a growable list because drops can
/// create positions with more moves than the standard list holds.
fn normal_moves(b: &mut Board) -> Vec<Move> {
    let mut candidates = Vec::new();
    b.generate_into(|m| candidates.push(m), false);
    candidates.retain(|&m| {
        // Kings cannot be captured, even if an internal caller constructs
        // a malformed position.
        let captured = b.captured(m);
        if captured != NO_PIECE && captured as usize % 6 == KING {
            return false;
        }
        b.make(m);
        let legal = !b.left_king_in_check();
        b.unmake();
        legal
    });
    candidates
}

/// The position after dropping a piece, or `None` if the drop is illegal.
///
/// Pawns may not be dropped on the first or last rank. A drop that leaves the player's own king
/// in check is illegal.
fn dropped(b: &Board, kind: usize, square: usize) -> Option<Board> {
    if kind >= KING
        || square >= 64
        || b.mailbox[square] != NO_PIECE
        || (kind == PAWN && matches!(square / 8, 0 | 7))
    {
        return None;
    }
    let mut next = b.clone();
    next.set(square, (b.side * 6 + kind) as u8);
    if next.in_check() {
        return None;
    }
    next.side ^= 1;
    next.en_passant = -1;
    next.halfmove = 0;
    if b.side == BLACK {
        next.fullmove = next.fullmove.checked_add(1)?;
    }
    // Rebuild the hash from the complete position. Drops have different bookkeeping from normal
    // moves and invalidate ordinary repetition.
    Board::from_fen(&next.to_fen()).ok()
}

/// Whether any drop, of any piece on any square, would answer the current check.
fn can_block_with_future_piece(b: &Board) -> bool {
    // All five kinds are considered regardless of the current bank.
    (0..5).any(|kind| (0..64).any(|square| dropped(b, kind, square).is_some()))
}

/// Parses a drop such as "N@f3" into (kind, square).
fn parse_drop(text: &str) -> Option<(usize, usize)> {
    let bytes = text.as_bytes();
    // The ASCII test also makes the slice below safe.
    if bytes.len() != 4 || bytes[1] != b'@' || !text.is_ascii() {
        return None;
    }
    let kind = DROP_PIECES.iter().position(|&p| p == bytes[0])?;
    Some((kind, parse_square(&text[2..])?))
}

impl Bughouse {
    /// A new match with both boards at the starting position and empty pockets.
    pub fn new() -> Self {
        Self {
            boards: [Board::start(), Board::start()],
            pockets: [[[0; 5]; 2]; 2],
            promoted: [0; 2],
            actions: 0,
            outcome: None,
        }
    }

    /// The position on a board as FEN, or `None` for an unknown board. Pockets are not
    /// included.
    pub fn fen(&self, board: usize) -> Option<String> {
        self.boards.get(board).map(Board::to_fen)
    }

    /// The pieces a seat holds, by kind, or `None` for an unknown seat.
    pub fn pocket(&self, board: usize, color: usize) -> Option<[u8; 5]> {
        self.pockets.get(board)?.get(color).copied()
    }

    /// Bitboard of promoted pawns on a board, or `None` for an unknown board.
    pub fn promoted_mask(&self, board: usize) -> Option<u64> {
        self.promoted.get(board).copied()
    }

    /// The result, once the match is over.
    pub fn outcome(&self) -> Option<Outcome> {
        self.outcome
    }

    /// Every move and drop a seat may play now. Empty if it is not that seat's turn, the match
    /// is over or the action limit is reached.
    pub fn legal_actions(&self, board: usize, color: usize) -> Vec<String> {
        if self.outcome.is_some() || self.actions >= MAX_ACTIONS || board >= 2 || color >= 2 {
            return vec![];
        }
        let mut b = self.boards[board].clone();
        if color != b.side {
            return vec![];
        }
        let mut actions: Vec<String> = normal_moves(&mut b).into_iter().map(|m| m.uci()).collect();
        for (kind, &piece) in DROP_PIECES.iter().enumerate() {
            if self.pockets[board][color][kind] == 0 {
                continue;
            }
            for square in 0..64 {
                if dropped(&b, kind, square).is_some() {
                    actions.push(format!("{}@{}", piece as char, square_name(square)));
                }
            }
        }
        actions
    }

    /// Plays a move or drop for a seat.
    ///
    /// # Errors
    ///
    /// Returns a short reason if the match is over, it is not that seat's turn, or the action
    /// is malformed or illegal. The match is then unchanged.
    pub fn apply(
        &mut self,
        board: usize,
        color: usize,
        action: &str,
    ) -> Result<Transition, &'static str> {
        if self.outcome.is_some() {
            return Err("match finished");
        }
        if board >= 2 || color >= 2 || self.boards[board].side != color {
            return Err("invalid seat or turn");
        }
        if self.actions >= MAX_ACTIONS {
            return Err("match action limit reached");
        }
        if !action.is_ascii() || !(4..=5).contains(&action.len()) {
            return Err("invalid action");
        }
        let b = &mut self.boards[board];
        let mut transfer = None;
        if let Some((kind, square)) = parse_drop(action) {
            if self.pockets[board][color][kind] == 0 {
                return Err("piece not in pocket");
            }
            let next = dropped(b, kind, square).ok_or("illegal drop")?;
            self.pockets[board][color][kind] -= 1;
            *b = next;
            self.promoted[board] &= !bit(square);
        } else {
            let m = normal_moves(b)
                .into_iter()
                .find(|m| m.uci() == action)
                .ok_or("illegal move")?;
            let captured = b.captured(m);
            let captured_square = if m.is_en_passant() {
                if color == BLACK {
                    m.to() + 8
                } else {
                    m.to() - 8
                }
            } else {
                m.to()
            };
            let old_mask = self.promoted[board];
            let was_promoted = old_mask & bit(m.from()) != 0;
            // A captured piece goes to the partner. The partner plays the opposite color, which
            // is also the color of the captured piece.
            if captured != NO_PIECE {
                let kind = if old_mask & bit(captured_square) != 0 {
                    PAWN
                } else {
                    captured as usize % 6
                };
                let partner = &mut self.pockets[1 - board][1 - color][kind];
                *partner = partner.checked_add(1).ok_or("pocket overflow")?;
                transfer = Some((1 - board, 1 - color, kind));
            }
            // Clear the mask wherever a piece left or was captured, then mark the destination
            // if the moving piece counts as promoted.
            self.promoted[board] &= !(bit(m.from()) | bit(m.to()) | bit(captured_square));
            if was_promoted || m.promotion().is_some() {
                self.promoted[board] |= bit(m.to());
            }
            b.play(m);
        }

        self.actions += 1;
        // Mate is final only if no drop could block it, because the partner may still supply a
        // piece.
        if b.in_check() && normal_moves(b).is_empty() && !can_block_with_future_piece(b) {
            self.outcome = Some(Outcome {
                // The mover's team wins. See the module documentation for the formula.
                winning_team: board ^ color,
                board,
                reason: FinishReason::Checkmate,
            });
        }
        Ok(Transition {
            board,
            color,
            action: action.to_owned(),
            transfer,
            outcome: self.outcome,
        })
    }

    /// Ends the match against a seat. Both boards then stop atomically. The match service calls
    /// this only after authoritative clock expiry or an authenticated resignation.
    ///
    /// # Errors
    ///
    /// Returns a short reason if the match is over, the seat is unknown or `reason` is
    /// checkmate, which only the rules can decide.
    pub fn forfeit(
        &mut self,
        board: usize,
        color: usize,
        reason: FinishReason,
    ) -> Result<Outcome, &'static str> {
        if self.outcome.is_some() || board >= 2 || color >= 2 {
            return Err("invalid or finished match");
        }
        if reason == FinishReason::Checkmate {
            return Err("checkmate is determined by the rules");
        }
        let outcome = Outcome {
            // The other team: one more XOR than for the seat's own team.
            winning_team: 1 ^ board ^ color,
            board,
            reason,
        };
        self.outcome = Some(outcome);
        Ok(outcome)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Follows one captured pawn to the partner's pocket and back onto the board.
    #[test]
    fn captures_transfer_to_the_other_board_and_drop_consumes_piece() {
        let mut g = Bughouse::new();
        g.apply(0, 0, "e2e4").unwrap();
        g.apply(0, 1, "d7d5").unwrap();
        let event = g.apply(0, 0, "e4d5").unwrap();
        assert_eq!(event.transfer, Some((1, 1, PAWN)));
        assert_eq!(g.pocket(1, 1).unwrap()[PAWN], 1);
        assert!(g.apply(1, 1, "P@e5").is_err());
        g.apply(1, 0, "e2e4").unwrap();
        assert!(g.apply(1, 1, "P@e4").is_err());
        assert!(g.apply(1, 1, "P@a1").is_err());
        assert!(g.apply(1, 1, "K@e5").is_err());
        assert_eq!(g.pocket(1, 1).unwrap()[PAWN], 1);
        assert!(g.legal_actions(1, 1).contains(&"P@e5".to_owned()));
        g.apply(1, 1, "P@e5").unwrap();
        assert_eq!(g.pocket(1, 1).unwrap()[PAWN], 0);
        assert!(g.fen(1).unwrap().contains("/4p3/4P3/"));
    }

    /// An en passant victim is transferred like any other captured pawn.
    #[test]
    fn en_passant_transfers_the_captured_pawn() {
        let mut g = Bughouse::new();
        for (i, m) in ["e2e4", "a7a6", "e4e5", "d7d5", "e5d6"].iter().enumerate() {
            g.apply(0, i % 2, m).unwrap();
        }
        assert_eq!(g.pocket(1, 1).unwrap()[PAWN], 1);
        assert_eq!(g.boards[0].mailbox[parse_square("d5").unwrap()], NO_PIECE);
    }

    /// A promoted queen is worth only a pawn to the side that captures it.
    #[test]
    fn captured_promoted_pawn_reverts_to_a_pawn() {
        let mut g = Bughouse::new();
        g.boards[0] = Board::from_fen("1r6/P6k/8/8/8/8/8/7K w - - 0 1").unwrap();
        g.apply(0, 0, "a7a8q").unwrap();
        assert_ne!(g.promoted_mask(0).unwrap() & bit(56), 0);
        let event = g.apply(0, 1, "b8a8").unwrap();
        assert_eq!(event.transfer, Some((1, 0, PAWN)));
        assert_eq!(g.promoted_mask(0), Some(0));
        assert_eq!(g.pocket(1, 0).unwrap(), [1, 0, 0, 0, 0]);
    }

    /// A check that a drop could block is not mate, even with an empty pocket.
    #[test]
    fn checked_player_can_wait_for_a_piece_and_cannot_drop_illegally() {
        let mut g = Bughouse::new();
        g.boards[0] = Board::from_fen("r7/8/8/8/8/8/2k5/K7 w - - 0 1").unwrap();
        assert!(g.boards[0].in_check());
        assert!(g.legal_actions(0, 0).is_empty());
        assert!(can_block_with_future_piece(&g.boards[0]));
        g.pockets[0][0][PAWN] = 1;
        assert!(g.apply(0, 0, "P@b3").is_err());
        g.apply(0, 0, "P@a2").unwrap();
        assert!(!g.boards[0].left_king_in_check());
    }

    /// Contact mate by a protected queen cannot be blocked, so it ends the match.
    #[test]
    fn unblockable_mate_ends_both_boards() {
        let mut g = Bughouse::new();
        g.boards[0] = Board::from_fen("7k/8/5KQ1/8/8/8/8/8 w - - 0 1").unwrap();
        let event = g.apply(0, 0, "g6g7").unwrap();
        assert_eq!(event.outcome.unwrap().winning_team, 0);
        assert_eq!(event.outcome.unwrap().reason, FinishReason::Checkmate);
        assert!(g.apply(1, 0, "e2e4").is_err());
        assert!(g.legal_actions(1, 0).is_empty());
    }

    /// A result on one board decides both.
    #[test]
    fn resignation_on_board_b_ends_both_boards() {
        let mut g = Bughouse::new();
        let outcome = g.forfeit(1, 0, FinishReason::Resignation).unwrap();
        assert_eq!(outcome.winning_team, 0);
        assert!(g.apply(0, 0, "e2e4").is_err());
    }
}
