//! The position: bitboards plus a square table, Zobrist hash, FEN, move generation, make/unmake.

use crate::attacks;
use crate::types::*;

// MARK: Zobrist keys, generated at compile time from a fixed seed.

const fn splitmix(state: u64) -> (u64, u64) {
    let s = state.wrapping_add(0x9E37_79B9_7F4A_7C15);
    let mut z = s;
    z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
    z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
    (s, z ^ (z >> 31))
}

struct Keys {
    piece: [[u64; 64]; 12],
    castling: [u64; 16],
    en_passant: [u64; 8],
    black: u64,
}

const fn make_keys() -> Keys {
    let mut state = 0x45_70_73_69_6C_6F_6E_u64; // "Epsilon"
    let mut k = Keys {
        piece: [[0; 64]; 12],
        castling: [0; 16],
        en_passant: [0; 8],
        black: 0,
    };
    let mut p = 0;
    while p < 12 {
        let mut s = 0;
        while s < 64 {
            let (n, v) = splitmix(state);
            state = n;
            k.piece[p][s] = v;
            s += 1;
        }
        p += 1;
    }
    let mut i = 0;
    while i < 16 {
        let (n, v) = splitmix(state);
        state = n;
        k.castling[i] = v;
        i += 1;
    }
    i = 0;
    while i < 8 {
        let (n, v) = splitmix(state);
        state = n;
        k.en_passant[i] = v;
        i += 1;
    }
    let (_, v) = splitmix(state);
    k.black = v;
    k
}

static KEYS: Keys = make_keys();

/// Castling rights kept when a piece moves from or to a square.
const fn castling_masks() -> [u8; 64] {
    let mut m = [15u8; 64];
    m[0] = 15 & !2;
    m[7] = 15 & !1;
    m[4] = 15 & !3;
    m[56] = 15 & !8;
    m[63] = 15 & !4;
    m[60] = 15 & !12;
    m
}
static CASTLING_MASK: [u8; 64] = castling_masks();

pub const START_FEN: &str = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1";

#[derive(Clone, Copy)]
struct Undo {
    mv: Move,
    captured: u8,
    castling: u8,
    en_passant: i8,
    halfmove: u16,
    fullmove: u16,
    hash: u64,
}

#[derive(Clone)]
pub struct Board {
    /// pieces[color * 6 + kind]
    pub pieces: [Bitboard; 12],
    pub by_color: [Bitboard; 2],
    /// Piece index on each square, or NO_PIECE.
    pub mailbox: [u8; 64],
    pub side: usize,
    /// 1 white kingside, 2 white queenside, 4 black kingside, 8 black queenside.
    pub castling: u8,
    /// En passant target square, or -1.
    pub en_passant: i8,
    pub halfmove: u16,
    pub fullmove: u16,
    pub hash: u64,
    history: Vec<Undo>,
    /// Hashes of earlier positions in the game, for repetition detection.
    game_hashes: Vec<u64>,
}

#[derive(Debug, PartialEq, Eq)]
pub struct FenError(pub String);

impl Board {
    pub fn start() -> Board {
        Board::from_fen(START_FEN).expect("start position")
    }

    pub fn from_fen(fen: &str) -> Result<Board, FenError> {
        let parts: Vec<&str> = fen.split_whitespace().collect();
        if parts.len() < 4 {
            return Err(FenError("expected at least four fields".into()));
        }
        let mut b = Board {
            pieces: [0; 12],
            by_color: [0; 2],
            mailbox: [NO_PIECE; 64],
            side: WHITE,
            castling: 0,
            en_passant: -1,
            halfmove: 0,
            fullmove: 1,
            hash: 0,
            history: Vec::with_capacity(256),
            game_hashes: Vec::new(),
        };
        let ranks: Vec<&str> = parts[0].split('/').collect();
        if ranks.len() != 8 {
            return Err(FenError("expected eight ranks".into()));
        }
        for (i, row) in ranks.iter().enumerate() {
            let rank = 7 - i;
            let mut file = 0usize;
            for c in row.chars() {
                if let Some(d) = c.to_digit(10) {
                    file += d as usize;
                    continue;
                }
                let kind = match c.to_ascii_lowercase() {
                    'p' => PAWN,
                    'n' => KNIGHT,
                    'b' => BISHOP,
                    'r' => ROOK,
                    'q' => QUEEN,
                    'k' => KING,
                    _ => return Err(FenError(format!("bad piece '{c}'"))),
                };
                if file > 7 {
                    return Err(FenError("rank too long".into()));
                }
                let color = if c.is_ascii_uppercase() { WHITE } else { BLACK };
                b.put((color * 6 + kind) as u8, rank * 8 + file);
                file += 1;
            }
            if file != 8 {
                return Err(FenError("rank of wrong length".into()));
            }
        }
        if b.pieces[KING].count_ones() != 1 || b.pieces[6 + KING].count_ones() != 1 {
            return Err(FenError("each side needs one king".into()));
        }
        b.side = match parts[1] {
            "w" => WHITE,
            "b" => BLACK,
            _ => return Err(FenError("side must be w or b".into())),
        };
        for c in parts[2].chars() {
            b.castling |= match c {
                'K' => 1,
                'Q' => 2,
                'k' => 4,
                'q' => 8,
                '-' => 0,
                _ => return Err(FenError(format!("bad castling '{c}'"))),
            };
        }
        b.en_passant = if parts[3] == "-" {
            -1
        } else {
            parse_square(parts[3]).ok_or_else(|| FenError("bad en passant square".into()))? as i8
        };
        b.halfmove = parts.get(4).and_then(|s| s.parse().ok()).unwrap_or(0);
        b.fullmove = parts.get(5).and_then(|s| s.parse().ok()).unwrap_or(1);
        b.hash = b.compute_hash();
        Ok(b)
    }

    pub fn to_fen(&self) -> String {
        let mut out = String::new();
        for rank in (0..8).rev() {
            let mut empty = 0;
            for file in 0..8 {
                let p = self.mailbox[rank * 8 + file];
                if p == NO_PIECE {
                    empty += 1;
                    continue;
                }
                if empty > 0 {
                    out.push_str(&empty.to_string());
                    empty = 0;
                }
                let c = ['p', 'n', 'b', 'r', 'q', 'k'][p as usize % 6];
                out.push(if (p as usize) < 6 {
                    c.to_ascii_uppercase()
                } else {
                    c
                });
            }
            if empty > 0 {
                out.push_str(&empty.to_string());
            }
            if rank > 0 {
                out.push('/');
            }
        }
        out.push_str(if self.side == WHITE { " w " } else { " b " });
        let mut rights = String::new();
        for (bitv, c) in [(1, 'K'), (2, 'Q'), (4, 'k'), (8, 'q')] {
            if self.castling & bitv != 0 {
                rights.push(c);
            }
        }
        out.push_str(if rights.is_empty() { "-" } else { &rights });
        out.push(' ');
        out.push_str(&if self.en_passant >= 0 {
            square_name(self.en_passant as usize)
        } else {
            "-".into()
        });
        out.push_str(&format!(" {} {}", self.halfmove, self.fullmove));
        out
    }

    fn compute_hash(&self) -> u64 {
        let mut h = 0u64;
        for s in 0..64 {
            let p = self.mailbox[s];
            if p != NO_PIECE {
                h ^= KEYS.piece[p as usize][s];
            }
        }
        h ^= KEYS.castling[self.castling as usize];
        if self.en_passant >= 0 {
            h ^= KEYS.en_passant[(self.en_passant & 7) as usize];
        }
        if self.side == BLACK {
            h ^= KEYS.black;
        }
        h
    }

    #[inline(always)]
    fn put(&mut self, piece: u8, s: usize) {
        self.pieces[piece as usize] |= bit(s);
        self.by_color[piece as usize / 6] |= bit(s);
        self.mailbox[s] = piece;
        self.hash ^= KEYS.piece[piece as usize][s];
    }

    #[inline(always)]
    fn remove(&mut self, s: usize) -> u8 {
        let piece = self.mailbox[s];
        self.pieces[piece as usize] &= !bit(s);
        self.by_color[piece as usize / 6] &= !bit(s);
        self.mailbox[s] = NO_PIECE;
        self.hash ^= KEYS.piece[piece as usize][s];
        piece
    }

    /// Puts a piece on an empty square (no move bookkeeping).
    pub(crate) fn set(&mut self, s: usize, piece: u8) {
        self.put(piece, s);
    }

    /// Empties a square if a piece stands there (no move bookkeeping).
    pub(crate) fn clear(&mut self, s: usize) {
        if self.mailbox[s] != NO_PIECE {
            self.remove(s);
        }
    }

    #[inline(always)]
    pub fn occupied(&self) -> Bitboard {
        self.by_color[0] | self.by_color[1]
    }

    #[inline(always)]
    pub fn king_square(&self, color: usize) -> usize {
        self.pieces[color * 6 + KING].trailing_zeros() as usize
    }

    /// Whether `square` is attacked by `color`.
    #[inline]
    pub fn is_attacked(&self, square: usize, color: usize) -> bool {
        let base = color * 6;
        if attacks::PAWN_ATTACKS[1 - color][square] & self.pieces[base + PAWN] != 0
            || attacks::KNIGHT[square] & self.pieces[base + KNIGHT] != 0
            || attacks::KING_ATTACKS[square] & self.pieces[base + KING] != 0
        {
            return true;
        }
        let occ = self.occupied();
        let queens = self.pieces[base + QUEEN];
        attacks::bishop(square, occ) & (self.pieces[base + BISHOP] | queens) != 0
            || attacks::rook(square, occ) & (self.pieces[base + ROOK] | queens) != 0
    }

    #[inline(always)]
    pub fn in_check(&self) -> bool {
        self.is_attacked(self.king_square(self.side), 1 - self.side)
    }

    /// After `make`, whether the side that just moved left its own king attacked.
    #[inline(always)]
    pub fn left_king_in_check(&self) -> bool {
        self.is_attacked(self.king_square(1 - self.side), self.side)
    }

    /// The piece index `m` captures, or NO_PIECE.
    #[inline(always)]
    pub fn captured(&self, m: Move) -> u8 {
        if m.is_en_passant() {
            ((1 - self.side) * 6) as u8
        } else {
            self.mailbox[m.to()]
        }
    }

    // MARK: Move generation

    /// Appends pseudo-legal moves. With `tactical_only`, only captures and queen promotions.
    pub fn generate(&self, list: &mut MoveList, tactical_only: bool) {
        self.generate_into(|m| list.push(m), tactical_only);
    }

    // Variant positions can exceed the standard fixed-capacity move list.
    // The callback is monomorphized, keeping the standard search allocation-free.
    pub(crate) fn generate_into(&self, mut push: impl FnMut(Move), tactical_only: bool) {
        let us = self.side;
        let them = 1 - us;
        let own = self.by_color[us];
        let enemy = self.by_color[them];
        let occ = own | enemy;
        let base = us * 6;
        let forward: isize = if us == WHITE { 8 } else { -8 };
        let start_rank = if us == WHITE { 1 } else { 6 };
        let last_rank = if us == WHITE { 7 } else { 0 };

        let mut pawns = self.pieces[base + PAWN];
        while pawns != 0 {
            let s = pawns.trailing_zeros() as usize;
            pawns &= pawns - 1;
            let one = (s as isize + forward) as usize;
            if self.mailbox[one] == NO_PIECE {
                if one >> 3 == last_rank {
                    push(Move::new(s, one, Some(QUEEN), 0));
                    if !tactical_only {
                        for k in [KNIGHT, BISHOP, ROOK] {
                            push(Move::new(s, one, Some(k), 0));
                        }
                    }
                } else if !tactical_only {
                    push(Move::new(s, one, None, 0));
                    let two = (one as isize + forward) as usize;
                    if s >> 3 == start_rank && self.mailbox[two] == NO_PIECE {
                        push(Move::new(s, two, None, Move::DOUBLE_PUSH));
                    }
                }
            }
            let mut caps = attacks::PAWN_ATTACKS[us][s] & enemy;
            while caps != 0 {
                let t = caps.trailing_zeros() as usize;
                caps &= caps - 1;
                if t >> 3 == last_rank {
                    for k in [QUEEN, ROOK, BISHOP, KNIGHT] {
                        push(Move::new(s, t, Some(k), 0));
                    }
                } else {
                    push(Move::new(s, t, None, 0));
                }
            }
            if self.en_passant >= 0 {
                let ep = self.en_passant as usize;
                let ep_rank = if us == WHITE { 5 } else { 2 };
                if attacks::PAWN_ATTACKS[us][s] & bit(ep) != 0
                    && ep >> 3 == ep_rank
                    && self.mailbox[(ep as isize - forward) as usize] == (them * 6 + PAWN) as u8
                {
                    push(Move::new(s, ep, None, Move::EN_PASSANT));
                }
            }
        }

        let targets = if tactical_only { enemy } else { !own };
        for kind in KNIGHT..=KING {
            let mut bb = self.pieces[base + kind];
            while bb != 0 {
                let s = bb.trailing_zeros() as usize;
                bb &= bb - 1;
                let mut a = match kind {
                    KNIGHT => attacks::KNIGHT[s],
                    BISHOP => attacks::bishop(s, occ),
                    ROOK => attacks::rook(s, occ),
                    QUEEN => attacks::bishop(s, occ) | attacks::rook(s, occ),
                    _ => attacks::KING_ATTACKS[s],
                } & targets;
                while a != 0 {
                    let t = a.trailing_zeros() as usize;
                    a &= a - 1;
                    push(Move::new(s, t, None, 0));
                }
            }
        }

        if !tactical_only && self.castling != 0 {
            let home = if us == WHITE { 0 } else { 56 };
            let (kingside, queenside) = if us == WHITE { (1, 2) } else { (4, 8) };
            let rook = (base + ROOK) as u8;
            let king = (base + KING) as u8;
            if self.castling & kingside != 0
                && self.mailbox[home + 7] == rook
                && self.mailbox[home + 4] == king
                && occ & (bit(home + 5) | bit(home + 6)) == 0
                && !self.is_attacked(home + 4, them)
                && !self.is_attacked(home + 5, them)
                && !self.is_attacked(home + 6, them)
            {
                push(Move::new(home + 4, home + 6, None, Move::CASTLE));
            }
            if self.castling & queenside != 0
                && self.mailbox[home] == rook
                && self.mailbox[home + 4] == king
                && occ & (bit(home + 1) | bit(home + 2) | bit(home + 3)) == 0
                && !self.is_attacked(home + 4, them)
                && !self.is_attacked(home + 3, them)
                && !self.is_attacked(home + 2, them)
            {
                push(Move::new(home + 4, home + 2, None, Move::CASTLE));
            }
        }
    }

    pub fn legal_moves(&mut self) -> Vec<Move> {
        let mut list = MoveList::new();
        self.generate(&mut list, false);
        let mut out = Vec::with_capacity(list.len());
        for &m in list.as_slice() {
            self.make(m);
            if !self.left_king_in_check() {
                out.push(m);
            }
            self.unmake();
        }
        out
    }

    pub fn has_legal_move(&mut self) -> bool {
        let mut list = MoveList::new();
        self.generate(&mut list, false);
        for &m in list.as_slice() {
            self.make(m);
            let ok = !self.left_king_in_check();
            self.unmake();
            if ok {
                return true;
            }
        }
        false
    }

    /// Finds the legal move with this UCI text, for example "e2e4".
    pub fn parse_uci(&mut self, text: &str) -> Option<Move> {
        self.legal_moves().into_iter().find(|m| m.uci() == text)
    }

    // MARK: Make / unmake

    pub fn make(&mut self, m: Move) {
        let from = m.from();
        let to = m.to();
        let mover = self.mailbox[from];
        let old_hash = self.hash;
        self.game_hashes.push(self.hash);
        let mut captured = NO_PIECE;
        if m.is_en_passant() {
            let victim = if self.side == WHITE { to - 8 } else { to + 8 };
            captured = self.remove(victim);
        } else if self.mailbox[to] != NO_PIECE {
            captured = self.remove(to);
        }
        self.history.push(Undo {
            mv: m,
            captured,
            castling: self.castling,
            en_passant: self.en_passant,
            halfmove: self.halfmove,
            fullmove: self.fullmove,
            hash: old_hash,
        });

        self.remove(from);
        let placed = match m.promotion() {
            Some(k) => (self.side * 6 + k) as u8,
            None => mover,
        };
        self.put(placed, to);
        if m.is_castle() {
            let home = if self.side == WHITE { 0 } else { 56 };
            let (rf, rt) = if to == home + 6 {
                (home + 7, home + 5)
            } else {
                (home, home + 3)
            };
            let rook = self.remove(rf);
            self.put(rook, rt);
        }

        self.hash ^= KEYS.castling[self.castling as usize];
        self.castling &= CASTLING_MASK[from] & CASTLING_MASK[to];
        self.hash ^= KEYS.castling[self.castling as usize];
        if self.en_passant >= 0 {
            self.hash ^= KEYS.en_passant[(self.en_passant & 7) as usize];
        }
        self.en_passant = if m.is_double_push() {
            ((from + to) / 2) as i8
        } else {
            -1
        };
        if self.en_passant >= 0 {
            self.hash ^= KEYS.en_passant[(self.en_passant & 7) as usize];
        }
        // FEN counters can start at the storage limit, even for trial moves.
        // Never wrap a draw clock or move number back to zero.
        self.halfmove = if mover as usize % 6 == PAWN || captured != NO_PIECE {
            0
        } else {
            self.halfmove.saturating_add(1)
        };
        if self.side == BLACK {
            self.fullmove = self.fullmove.saturating_add(1);
        }
        self.side ^= 1;
        self.hash ^= KEYS.black;
    }

    pub fn unmake(&mut self) {
        let u = self.history.pop().expect("unmake without make");
        self.game_hashes.pop();
        self.side ^= 1;
        let m = u.mv;
        let from = m.from();
        let to = m.to();
        let moved = self.remove(to);
        self.put(
            if m.promotion().is_some() {
                (self.side * 6 + PAWN) as u8
            } else {
                moved
            },
            from,
        );
        if m.is_castle() {
            let home = if self.side == WHITE { 0 } else { 56 };
            let (rf, rt) = if to == home + 6 {
                (home + 7, home + 5)
            } else {
                (home, home + 3)
            };
            let rook = self.remove(rt);
            self.put(rook, rf);
        }
        if u.captured != NO_PIECE {
            let at = if m.is_en_passant() {
                if self.side == WHITE {
                    to - 8
                } else {
                    to + 8
                }
            } else {
                to
            };
            self.put(u.captured, at);
        }
        self.castling = u.castling;
        self.en_passant = u.en_passant;
        self.halfmove = u.halfmove;
        self.fullmove = u.fullmove;
        self.hash = u.hash;
    }

    /// Passes the move (for null-move pruning). Repetitions are not counted across it.
    pub fn make_null(&mut self) {
        self.game_hashes.push(self.hash);
        self.history.push(Undo {
            mv: Move::NONE,
            captured: NO_PIECE,
            castling: self.castling,
            en_passant: self.en_passant,
            halfmove: self.halfmove,
            fullmove: self.fullmove,
            hash: self.hash,
        });
        if self.en_passant >= 0 {
            self.hash ^= KEYS.en_passant[(self.en_passant & 7) as usize];
            self.en_passant = -1;
        }
        self.halfmove = 0;
        self.side ^= 1;
        self.hash ^= KEYS.black;
    }

    pub fn unmake_null(&mut self) {
        let u = self.history.pop().expect("unmake_null without make_null");
        self.game_hashes.pop();
        self.side ^= 1;
        self.en_passant = u.en_passant;
        self.halfmove = u.halfmove;
        self.fullmove = u.fullmove;
        self.hash = u.hash;
    }

    /// The last move made in the search or game, if any (Move::NONE after a null move).
    pub fn last_move(&self) -> Option<Move> {
        self.history.last().map(|u| u.mv)
    }

    /// The same position with colours swapped and the board mirrored (UCI `flip`).
    pub fn flipped(&self) -> Board {
        let fen = self.to_fen();
        let f: Vec<&str> = fen.split(' ').collect();
        let swap = |c: char| {
            if c.is_ascii_uppercase() {
                c.to_ascii_lowercase()
            } else {
                c.to_ascii_uppercase()
            }
        };
        let placement: Vec<String> = f[0]
            .split('/')
            .rev()
            .map(|r| r.chars().map(swap).collect())
            .collect();
        let side = if f[1] == "w" { "b" } else { "w" };
        let castling: String = if f[2] == "-" {
            "-".into()
        } else {
            let c: String = f[2].chars().map(swap).collect();
            let order = |ch: &char| "KQkq".find(*ch).unwrap_or(9);
            let mut v: Vec<char> = c.chars().collect();
            v.sort_by_key(order);
            v.into_iter().collect()
        };
        let ep = if f[3] == "-" {
            "-".to_string()
        } else {
            let mut ch = f[3].chars();
            let file = ch.next().unwrap();
            let rank = ch.next().unwrap().to_digit(10).unwrap();
            format!("{file}{}", 9 - rank)
        };
        Board::from_fen(&format!(
            "{} {side} {castling} {ep} {} {}",
            placement.join("/"),
            f[4],
            f[5]
        ))
        .unwrap_or_else(|_| self.clone())
    }

    /// Non-pawn material of both sides, in centipawns.
    pub fn non_pawn_material(&self) -> i32 {
        (0..12)
            .filter(|p| p % 6 != PAWN && p % 6 != KING)
            .map(|p| self.pieces[p].count_ones() as i32 * VALUES[p % 6])
            .sum()
    }

    /// Whether a pseudo-legal move gives check (false if it is illegal).
    pub fn gives_check(&mut self, m: Move) -> bool {
        self.make(m);
        let check = !self.left_king_in_check() && self.in_check();
        self.unmake();
        check
    }

    /// Whether the side to move has a piece other than pawns and the king.
    pub fn has_non_pawn_material(&self, color: usize) -> bool {
        let b = color * 6;
        self.pieces[b + KNIGHT]
            | self.pieces[b + BISHOP]
            | self.pieces[b + ROOK]
            | self.pieces[b + QUEEN]
            != 0
    }

    /// Key of the pawn structure, for the correction history.
    pub fn pawn_key(&self) -> u64 {
        let w = self.pieces[PAWN].wrapping_mul(0x9E37_79B9_7F4A_7C15);
        let bl = self.pieces[6 + PAWN].wrapping_mul(0xC2B2_AE3D_27D4_EB4F);
        (w ^ bl.rotate_left(31)) ^ (w >> 29)
    }

    /// Static exchange evaluation: whether the exchange `m` starts on its target square
    /// gains at least `threshold` centipawns for the side to move.
    pub fn see_ge(&self, m: Move, threshold: i32) -> bool {
        const V: [i32; 6] = [100, 320, 330, 500, 950, 20_000];
        if m.is_castle() {
            return threshold <= 0;
        }
        let from = m.from();
        let to = m.to();
        let mut swap = if m.is_en_passant() {
            V[PAWN]
        } else if self.mailbox[to] != NO_PIECE {
            V[self.mailbox[to] as usize % 6]
        } else {
            0
        } - threshold;
        if let Some(k) = m.promotion() {
            swap += V[k] - V[PAWN];
        }
        if swap < 0 {
            return false;
        }
        let moved = match m.promotion() {
            Some(k) => k,
            None => self.mailbox[from] as usize % 6,
        };
        swap = V[moved] - swap;
        if swap <= 0 {
            return true;
        }
        let mut occ = self.occupied() ^ bit(from) ^ bit(to);
        if m.is_en_passant() {
            occ ^= bit(if self.side == WHITE { to - 8 } else { to + 8 });
        }
        let bishops = self.pieces[BISHOP]
            | self.pieces[6 + BISHOP]
            | self.pieces[QUEEN]
            | self.pieces[6 + QUEEN];
        let rooks =
            self.pieces[ROOK] | self.pieces[6 + ROOK] | self.pieces[QUEEN] | self.pieces[6 + QUEEN];
        let attackers_of = |occ: Bitboard| -> Bitboard {
            (attacks::PAWN_ATTACKS[BLACK][to] & self.pieces[PAWN])
                | (attacks::PAWN_ATTACKS[WHITE][to] & self.pieces[6 + PAWN])
                | (attacks::KNIGHT[to] & (self.pieces[KNIGHT] | self.pieces[6 + KNIGHT]))
                | (attacks::KING_ATTACKS[to] & (self.pieces[KING] | self.pieces[6 + KING]))
                | (attacks::bishop(to, occ) & bishops)
                | (attacks::rook(to, occ) & rooks)
        };
        let mut attackers = attackers_of(occ) & occ;
        let mut stm = self.side;
        let mut result = true;
        loop {
            stm ^= 1;
            attackers &= occ;
            let mine = attackers & self.by_color[stm];
            if mine == 0 {
                break;
            }
            result = !result;
            // Least valuable attacker.
            let mut kind = PAWN;
            let mut found = 0;
            while kind <= KING {
                found = mine & self.pieces[stm * 6 + kind];
                if found != 0 {
                    break;
                }
                kind += 1;
            }
            if kind == KING {
                // The king may capture only if the other side has no attackers left.
                return if attackers & self.by_color[stm ^ 1] != 0 {
                    !result
                } else {
                    result
                };
            }
            swap = V[kind] - swap;
            if swap < i32::from(result) {
                break;
            }
            occ ^= found & found.wrapping_neg();
            // Uncover x-ray attackers behind the captured piece.
            attackers |= (attacks::bishop(to, occ) & bishops) | (attacks::rook(to, occ) & rooks);
        }
        result
    }

    /// Makes a move for good: it becomes part of the game history used for repetitions.
    pub fn play(&mut self, m: Move) {
        self.make(m);
        self.history.clear();
    }

    /// Whether the current position occurred before, within the reversible moves.
    pub fn is_repetition(&self) -> bool {
        let n = self.game_hashes.len();
        let window = (self.halfmove as usize).min(n);
        let mut i = 2;
        while i <= window {
            if self.game_hashes[n - i] == self.hash {
                return true;
            }
            i += 2;
        }
        false
    }

    // MARK: Perft

    pub fn perft(&mut self, depth: u32) -> u64 {
        if depth == 0 {
            return 1;
        }
        let mut list = MoveList::new();
        self.generate(&mut list, false);
        let mut total = 0;
        for &m in list.as_slice() {
            self.make(m);
            if !self.left_king_in_check() {
                total += if depth == 1 { 1 } else { self.perft(depth - 1) };
            }
            self.unmake();
        }
        total
    }
}
