//! Deterministic two-board bughouse rules. Transport, clocks and authorization
//! belong to the online match service, not this state machine.
//!
//! Team 0 is A-white/B-black; team 1 is A-black/B-white.
//! A check that can be answered by a hypothetical drop may wait for a transfer.
//! Stalemated players may wait for a transfer or timeout. No standard-chess
//! repetition, insufficient-material or fifty-move draws apply.

use crate::board::Board;
use crate::types::{bit, parse_square, square_name, Move, BLACK, KING, NO_PIECE, PAWN};

const MAX_ACTIONS: usize = 20_000;
const DROP_PIECES: &[u8; 5] = b"PNBRQ";

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum FinishReason {
    Checkmate,
    Resignation,
    Timeout,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct Outcome {
    pub winning_team: usize,
    pub board: usize,
    pub reason: FinishReason,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Transition {
    pub board: usize,
    pub color: usize,
    pub action: String,
    /// The receiving board, receiving color, and piece kind.
    pub transfer: Option<(usize, usize, usize)>,
    pub outcome: Option<Outcome>,
}

#[derive(Clone)]
pub struct Bughouse {
    boards: [Board; 2],
    pockets: [[[u8; 5]; 2]; 2],
    promoted: [u64; 2],
    actions: usize,
    outcome: Option<Outcome>,
}

impl Default for Bughouse {
    fn default() -> Self {
        Self::new()
    }
}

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
    // Rebuild hash from the complete position; drops have different
    // bookkeeping from normal moves and invalidate ordinary repetition.
    Board::from_fen(&next.to_fen()).ok()
}

fn can_block_with_future_piece(b: &Board) -> bool {
    // All five kinds are considered regardless of the current bank.
    (0..5).any(|kind| (0..64).any(|square| dropped(b, kind, square).is_some()))
}

fn parse_drop(text: &str) -> Option<(usize, usize)> {
    let bytes = text.as_bytes();
    if bytes.len() != 4 || bytes[1] != b'@' || !text.is_ascii() {
        return None;
    }
    let kind = DROP_PIECES.iter().position(|&p| p == bytes[0])?;
    Some((kind, parse_square(&text[2..])?))
}

impl Bughouse {
    pub fn new() -> Self {
        Self {
            boards: [Board::start(), Board::start()],
            pockets: [[[0; 5]; 2]; 2],
            promoted: [0; 2],
            actions: 0,
            outcome: None,
        }
    }

    pub fn fen(&self, board: usize) -> Option<String> {
        self.boards.get(board).map(Board::to_fen)
    }

    pub fn pocket(&self, board: usize, color: usize) -> Option<[u8; 5]> {
        self.pockets.get(board)?.get(color).copied()
    }

    pub fn promoted_mask(&self, board: usize) -> Option<u64> {
        self.promoted.get(board).copied()
    }

    pub fn outcome(&self) -> Option<Outcome> {
        self.outcome
    }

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
            self.promoted[board] &= !(bit(m.from()) | bit(m.to()) | bit(captured_square));
            if was_promoted || m.promotion().is_some() {
                self.promoted[board] |= bit(m.to());
            }
            b.play(m);
        }

        self.actions += 1;
        if b.in_check() && normal_moves(b).is_empty() && !can_block_with_future_piece(b) {
            self.outcome = Some(Outcome {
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

    /// The match service calls this only after authoritative clock expiry or
    /// an authenticated resignation. Both boards then stop atomically.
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

    #[test]
    fn en_passant_transfers_the_captured_pawn() {
        let mut g = Bughouse::new();
        for (i, m) in ["e2e4", "a7a6", "e4e5", "d7d5", "e5d6"].iter().enumerate() {
            g.apply(0, i % 2, m).unwrap();
        }
        assert_eq!(g.pocket(1, 1).unwrap()[PAWN], 1);
        assert_eq!(g.boards[0].mailbox[parse_square("d5").unwrap()], NO_PIECE);
    }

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

    #[test]
    fn resignation_on_board_b_ends_both_boards() {
        let mut g = Bughouse::new();
        let outcome = g.forfeit(1, 0, FinishReason::Resignation).unwrap();
        assert_eq!(outcome.winning_team, 0);
        assert!(g.apply(0, 0, "e2e4").is_err());
    }
}
