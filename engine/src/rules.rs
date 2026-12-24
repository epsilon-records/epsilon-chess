//! Rules helpers on `Board` used by the procedure and the app: piece lookup, attackers,
//! exchange evaluation, algebraic notation, and game-ending conditions.
//!
//! These favor clarity over speed. Many allocate or copy the board, so apart from
//! [`Board::has_insufficient_material`] the search does not use them.

use crate::attacks;
use crate::board::Board;
use crate::types::*;

/// Lower-case piece names by kind.
pub const PIECE_NAMES: [&str; 6] = ["pawn", "knight", "bishop", "rook", "queen", "king"];
/// Piece letters in standard algebraic notation, by kind. Pawns have none.
pub const SAN_LETTERS: [&str; 6] = ["", "N", "B", "R", "Q", "K"];
/// Color names by color index.
pub const COLOR_NAMES: [&str; 2] = ["White", "Black"];

/// A piece's worth in an exchange. The king counts as priceless, so no exchange ever gives it
/// up.
#[inline(always)]
pub fn exchange_value(kind: usize) -> i32 {
    if kind == KING {
        10_000
    } else {
        VALUES[kind]
    }
}

/// Rook directions as (file, rank) steps.
pub const ROOK_DIRS: [(i32, i32); 4] = [(1, 0), (-1, 0), (0, 1), (0, -1)];
/// Bishop directions as (file, rank) steps.
pub const BISHOP_DIRS: [(i32, i32); 4] = [(1, 1), (1, -1), (-1, 1), (-1, -1)];

/// The directions a slider moves in, or none for the other kinds.
pub fn sliding_dirs(kind: usize) -> &'static [(i32, i32)] {
    const QUEEN_DIRS: [(i32, i32); 8] = [
        (1, 0),
        (-1, 0),
        (0, 1),
        (0, -1),
        (1, 1),
        (1, -1),
        (-1, 1),
        (-1, -1),
    ];
    match kind {
        BISHOP => &BISHOP_DIRS,
        ROOK => &ROOK_DIRS,
        QUEEN => &QUEEN_DIRS,
        _ => &[],
    }
}

/// The square one step away, or `None` beyond the edge of the board.
#[inline(always)]
fn step(s: usize, df: i32, dr: i32) -> Option<usize> {
    let f = (s & 7) as i32 + df;
    let r = (s >> 3) as i32 + dr;
    if (0..8).contains(&f) && (0..8).contains(&r) {
        Some((r * 8 + f) as usize)
    } else {
        None
    }
}

impl Board {
    /// The (color, kind) on a square, if occupied.
    #[inline(always)]
    pub fn piece_at(&self, s: usize) -> Option<(usize, usize)> {
        let p = self.mailbox[s];
        if p == NO_PIECE {
            None
        } else {
            Some((p as usize / 6, p as usize % 6))
        }
    }

    /// Bitboard of `color`'s pieces attacking `target` with the board as it stands.
    pub fn attackers_bb(&self, target: usize, color: usize) -> Bitboard {
        let base = color * 6;
        let occ = self.occupied();
        let queens = self.pieces[base + QUEEN];
        (attacks::PAWN_ATTACKS[1 - color][target] & self.pieces[base + PAWN])
            | (attacks::KNIGHT[target] & self.pieces[base + KNIGHT])
            | (attacks::KING_ATTACKS[target] & self.pieces[base + KING])
            | (attacks::bishop(target, occ) & (self.pieces[base + BISHOP] | queens))
            | (attacks::rook(target, occ) & (self.pieces[base + ROOK] | queens))
    }

    /// [`Board::attackers_bb`] as a list of squares, lowest first.
    pub fn attackers(&self, target: usize, color: usize) -> Vec<usize> {
        squares(self.attackers_bb(target, color))
    }

    /// Squares the piece on `s` attacks (for pawns, the two capture squares).
    pub fn attacked_from(&self, s: usize) -> Bitboard {
        let Some((color, kind)) = self.piece_at(s) else {
            return 0;
        };
        let occ = self.occupied();
        match kind {
            PAWN => attacks::PAWN_ATTACKS[color][s],
            KNIGHT => attacks::KNIGHT[s],
            BISHOP => attacks::bishop(s, occ),
            ROOK => attacks::rook(s, occ),
            QUEEN => attacks::bishop(s, occ) | attacks::rook(s, occ),
            _ => attacks::KING_ATTACKS[s],
        }
    }

    /// The first occupied square from `s` (exclusive) in direction (df, dr).
    pub fn first_piece(&self, s: usize, df: i32, dr: i32) -> Option<usize> {
        let mut t = step(s, df, dr);
        while let Some(x) = t {
            if self.mailbox[x] != NO_PIECE {
                return Some(x);
            }
            t = step(x, df, dr);
        }
        None
    }

    /// The board after `m`, as a new value (for analysis; the search uses make/unmake).
    pub fn after(&self, m: Move) -> Board {
        let mut b = self.clone();
        b.make(m);
        b
    }

    /// The piece (color, kind) that `m` captures, if any.
    pub fn captured_piece(&self, m: Move) -> Option<(usize, usize)> {
        if m.is_en_passant() {
            Some((1 - self.side, PAWN))
        } else {
            self.piece_at(m.to())
        }
    }

    /// The king's square. Same as [`Board::king_square`].
    pub fn king_square_of(&self, color: usize) -> usize {
        self.king_square(color)
    }

    /// Static exchange evaluation: what `color` expects to win, in centipawns, on `target` by
    /// capturing first. Both sides recapture with their least valuable unit and stop when going
    /// on would lose. Pawns capturing onto the last rank promote to a queen.
    ///
    /// Unlike [`Board::see_ge`] this plays the exchange out on a copy of the board and returns
    /// the amount, for use in explanations. The two use slightly different piece values. Pins
    /// are ignored here too.
    pub fn exchange_gain(&self, target: usize, color: usize) -> i32 {
        let Some((vc, vk)) = self.piece_at(target) else {
            return 0;
        };
        if vc == color || vk == KING {
            return 0;
        }
        let mut b = self.clone();
        // gains[i] is the balance after capture i for the side that made it, if the exchange
        // stopped there.
        let mut gains: Vec<i32> = Vec::with_capacity(16);
        // The value of whatever stands on the target and is captured next.
        let mut on_square = exchange_value(vk);
        let mut side = color;
        while let Some(from) = b.least_valuable_attacker(target, side) {
            let (_, kind) = b.piece_at(from).unwrap();
            if kind == KING {
                // The king may only capture onto a square the other side no longer attacks.
                let mut probe = b.clone();
                probe.raw_move(from, target, (side * 6 + KING) as u8);
                if probe.least_valuable_attacker(target, 1 - side).is_some() {
                    break;
                }
            }
            let rank = target >> 3;
            let promotes = kind == PAWN && (rank == 0 || rank == 7);
            let placed_kind = if promotes { QUEEN } else { kind };
            let promotion_gain = if promotes {
                VALUES[QUEEN] - VALUES[PAWN]
            } else {
                0
            };
            gains.push(on_square + promotion_gain - gains.last().copied().unwrap_or(0));
            on_square = exchange_value(placed_kind);
            b.raw_move(from, target, (side * 6 + placed_kind) as u8);
            side = 1 - side;
        }
        if gains.is_empty() {
            return 0;
        }
        // Work backwards: at each step a side either stops or continues, whichever is better
        // for it.
        for i in (1..gains.len()).rev() {
            gains[i - 1] = -(-gains[i - 1]).max(gains[i]);
        }
        gains[0]
    }

    /// The attacker of `target` that would be risked first in an exchange.
    fn least_valuable_attacker(&self, target: usize, color: usize) -> Option<usize> {
        let bb = self.attackers_bb(target, color);
        // Ties between equal values go to the knight, then the lowest square.
        let mut best: Option<(i32, usize, usize)> = None;
        for s in squares(bb) {
            let (_, kind) = self.piece_at(s).unwrap();
            let key = (exchange_value(kind), kind, s);
            if best.is_none_or(|b| (key.0, key.1, key.2) < (b.0, b.1, b.2)) {
                best = Some(key);
            }
        }
        best.map(|b| b.2)
    }

    /// Material the piece on `square` stands to lose if the opponent starts an exchange there.
    pub fn exposure(&self, square: usize) -> i32 {
        match self.piece_at(square) {
            Some((color, kind)) if kind != KING => self.exchange_gain(square, 1 - color).max(0),
            _ => 0,
        }
    }

    /// Every piece of `color` that can be won by exchange, worst first.
    pub fn threats_against(&self, color: usize) -> Vec<(usize, i32)> {
        let mut list: Vec<(usize, i32)> = squares(self.by_color[color])
            .into_iter()
            .filter_map(|s| {
                let loss = self.exposure(s);
                (loss > 0).then_some((s, loss))
            })
            .collect();
        list.sort_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(&b.0)));
        list
    }

    // MARK: Notation

    /// Standard algebraic notation for a legal move.
    pub fn san(&mut self, m: Move) -> String {
        let Some((_, kind)) = self.piece_at(m.from()) else {
            return m.uci();
        };
        let mut text;
        if m.is_castle() {
            text = if m.to() & 7 == 6 {
                "O-O".to_string()
            } else {
                "O-O-O".to_string()
            };
        } else {
            let capture = self.captured_piece(m).is_some();
            if kind == PAWN {
                text = String::new();
                if capture {
                    text.push((b'a' + (m.from() & 7) as u8) as char);
                    text.push('x');
                }
                text += &square_name(m.to());
                if let Some(p) = m.promotion() {
                    text.push('=');
                    text += SAN_LETTERS[p];
                }
            } else {
                text = SAN_LETTERS[kind].to_string();
                // Several pieces of one kind can reach the square. Name the origin by file if
                // that settles it, otherwise by rank, otherwise by both.
                let rivals: Vec<Move> = self
                    .legal_moves()
                    .into_iter()
                    .filter(|r| {
                        r.to() == m.to()
                            && r.from() != m.from()
                            && self.piece_at(r.from()).map(|p| p.1) == Some(kind)
                    })
                    .collect();
                if !rivals.is_empty() {
                    let share_file = rivals.iter().any(|r| r.from() & 7 == m.from() & 7);
                    let share_rank = rivals.iter().any(|r| r.from() >> 3 == m.from() >> 3);
                    if !share_file {
                        text.push((b'a' + (m.from() & 7) as u8) as char);
                    } else if !share_rank {
                        text.push((b'1' + (m.from() >> 3) as u8) as char);
                    } else {
                        text += &square_name(m.from());
                    }
                }
                if capture {
                    text.push('x');
                }
                text += &square_name(m.to());
            }
        }
        // Try the move to see whether it gives check (+) or mate (#).
        self.make(m);
        if self.in_check() {
            text.push(if self.has_legal_move() { '+' } else { '#' });
        }
        self.unmake();
        text
    }

    /// A line of moves in algebraic notation, separated by spaces, for example "Qg8+ Rxg8
    /// Nf7#". The first move is played from this position.
    pub fn san_line(&self, moves: &[Move]) -> String {
        let mut b = self.clone();
        let mut out: Vec<String> = Vec::with_capacity(moves.len());
        for &m in moves {
            out.push(b.san(m));
            b.make(m);
        }
        out.join(" ")
    }

    // MARK: Game end

    /// Neither side can possibly mate: K v K, K + one minor v K, or only same-colored bishops.
    pub fn has_insufficient_material(&self) -> bool {
        let others: Vec<(usize, usize)> = (0..64)
            .filter_map(|s| self.piece_at(s).filter(|p| p.1 != KING).map(|p| (s, p.1)))
            .collect();
        if others.is_empty() {
            return true;
        }
        if others.len() == 1 && (others[0].1 == KNIGHT || others[0].1 == BISHOP) {
            return true;
        }
        if others.iter().all(|p| p.1 == BISHOP) {
            // File plus rank is even on dark squares and odd on light ones.
            let first = ((others[0].0 & 7) + (others[0].0 >> 3)) % 2;
            return others.iter().all(|p| ((p.0 & 7) + (p.0 >> 3)) % 2 == first);
        }
        false
    }

    /// Whether `color` could still deliver mate by some legal sequence, for resignation and
    /// flag fall.
    ///
    /// The rules give a draw instead of a loss if the opponent cannot mate. "No" is always
    /// proven. "Yes" is conservative: it does not prove that a mate can be reached.
    pub fn has_mating_material(&self, color: usize) -> bool {
        if !self.material_allows_mate(color) || self.sealed_pawns() {
            return false;
        }
        // A compulsory capture can remove the last mating piece or blocker. Look one ply ahead
        // when there is only one legal move.
        let mut board = self.clone();
        if let [only] = board.legal_moves().as_slice() {
            board.make(*only);
            return board.material_allows_mate(color);
        }
        true
    }

    /// Whether the pawns are locked for good and neither king can break through, so that nobody
    /// can ever win.
    ///
    /// Only kings and pawns may be on the board. The proof ignores the opposing king when
    /// exploring each king's reachable region, so no possible break is missed.
    fn sealed_pawns(&self) -> bool {
        // Any other piece, a possible en passant capture or a pawn that can advance rules it
        // out. The shifts move every pawn one step forward.
        let pawns = [self.pieces[PAWN], self.pieces[6 + PAWN]];
        let all = pawns[WHITE] | pawns[BLACK];
        if all == 0
            || self.en_passant >= 0
            || self.occupied().count_ones() != all.count_ones() + 2
            || ((pawns[WHITE] << 8) | (pawns[BLACK] >> 8)) & !all != 0
        {
            return false;
        }
        for side in [WHITE, BLACK] {
            let enemy = pawns[1 - side];
            let mut attacks = 0;
            let mut remaining = enemy;
            while remaining != 0 {
                attacks |= attacks::PAWN_ATTACKS[1 - side][remaining.trailing_zeros() as usize];
                remaining &= remaining - 1;
            }
            // An available pawn capture or an existing check invalidates the proof.
            if attacks & self.by_color[side] != 0 {
                return false;
            }
            // Flood fill of the squares the king can walk to, avoiding pawn attacks and its own
            // pawns. Reaching an enemy pawn means that it could capture it.
            let mut frontier = self.pieces[6 * side + KING];
            let mut seen = frontier;
            while frontier != 0 {
                let next = attacks::KING_ATTACKS[frontier.trailing_zeros() as usize]
                    & !(seen | attacks | pawns[side]);
                if next & enemy != 0 {
                    return false;
                }
                frontier = (frontier & (frontier - 1)) | next;
                seen |= next;
            }
        }
        true
    }

    /// Whether the pieces on the board could form any mating position for `color`, counting the
    /// opponent's pieces as possible blockers.
    fn material_allows_mate(&self, color: usize) -> bool {
        let own = &self.pieces[color * 6..];
        let other = &self.pieces[(1 - color) * 6..];
        // A pawn can promote, and a rook or queen mates with the king's help.
        if own[PAWN] | own[ROOK] | own[QUEEN] != 0 {
            return true;
        }
        if own[KNIGHT] != 0 {
            // A lone knight can use an enemy blocker, except a queen, which can always take the
            // checking knight in such a net.
            return own[KNIGHT].count_ones() > 1
                || own[BISHOP] != 0
                || other[PAWN] | other[KNIGHT] | other[BISHOP] | other[ROOK] != 0;
        }
        if own[BISHOP] == 0 {
            return false;
        }
        // Bishops confined to squares of one color need an opposite-color bishop or a pawn or
        // knight to obstruct the defending king.
        const LIGHT: u64 = 0x55AA_55AA_55AA_55AA;
        let bishops = own[BISHOP] | other[BISHOP];
        other[PAWN] | other[KNIGHT] != 0 || (bishops & LIGHT != 0 && bishops & !LIGHT != 0)
    }

    /// The position for repetition purposes: pieces, side, castling, and en passant only when
    /// an en passant capture is actually legal.
    ///
    /// This follows the wording of the rule. The Zobrist hash is stricter, because it includes
    /// every en passant target.
    pub fn repetition_key(&mut self) -> String {
        let fen = self.to_fen();
        let mut parts: Vec<String> = fen.split(' ').take(4).map(String::from).collect();
        // A target nobody can use does not make the position different.
        if self.en_passant >= 0 && !self.legal_moves().iter().any(|m| m.is_en_passant()) {
            parts[3] = "-".into();
        }
        parts.join(" ")
    }

    /// Moves a piece without any bookkeeping (for exchange evaluation only).
    fn raw_move(&mut self, from: usize, to: usize, placed: u8) {
        self.clear(from);
        self.clear(to);
        self.set(to, placed);
    }
}

/// The squares of a bitboard as a list, lowest first.
pub fn squares(mut bb: Bitboard) -> Vec<usize> {
    let mut v = Vec::with_capacity(bb.count_ones() as usize);
    while bb != 0 {
        v.push(bb.trailing_zeros() as usize);
        bb &= bb - 1;
    }
    v
}
