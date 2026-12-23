//! Squares, pieces and the compact move encoding.

pub type Bitboard = u64;

pub const WHITE: usize = 0;
pub const BLACK: usize = 1;

pub const PAWN: usize = 0;
pub const KNIGHT: usize = 1;
pub const BISHOP: usize = 2;
pub const ROOK: usize = 3;
pub const QUEEN: usize = 4;
pub const KING: usize = 5;

/// Centipawn material values by kind. The king has no material value.
pub const VALUES: [i32; 6] = [100, 300, 300, 500, 900, 0];

/// A piece index: color * 6 + kind, or NO_PIECE.
pub const NO_PIECE: u8 = 12;

#[inline(always)]
pub const fn bit(s: usize) -> Bitboard {
    1u64 << s
}

#[inline(always)]
pub fn square_name(s: usize) -> String {
    let f = (b'a' + (s & 7) as u8) as char;
    let r = (b'1' + (s >> 3) as u8) as char;
    format!("{f}{r}")
}

pub fn parse_square(text: &str) -> Option<usize> {
    let b = text.as_bytes();
    if b.len() != 2 || !(b'a'..=b'h').contains(&b[0]) || !(b'1'..=b'8').contains(&b[1]) {
        return None;
    }
    Some(((b[1] - b'1') * 8 + (b[0] - b'a')) as usize)
}

/// from (6 bits), to (6), promotion kind + 1 (3), flags (3). Zero means "no move".
#[derive(Clone, Copy, PartialEq, Eq, Hash, Debug, Default)]
pub struct Move(pub u32);

impl Move {
    pub const NONE: Move = Move(0);
    pub const CASTLE: u32 = 1;
    pub const EN_PASSANT: u32 = 2;
    pub const DOUBLE_PUSH: u32 = 4;

    #[inline(always)]
    pub const fn new(from: usize, to: usize, promotion: Option<usize>, flags: u32) -> Move {
        let p = match promotion {
            Some(k) => k as u32 + 1,
            None => 0,
        };
        Move(from as u32 | (to as u32) << 6 | p << 12 | flags << 15)
    }

    #[inline(always)]
    pub const fn from(self) -> usize {
        (self.0 & 63) as usize
    }
    #[inline(always)]
    pub const fn to(self) -> usize {
        ((self.0 >> 6) & 63) as usize
    }
    #[inline(always)]
    pub const fn promotion(self) -> Option<usize> {
        let p = (self.0 >> 12) & 7;
        if p == 0 {
            None
        } else {
            Some(p as usize - 1)
        }
    }
    #[inline(always)]
    pub const fn flags(self) -> u32 {
        self.0 >> 15
    }
    #[inline(always)]
    pub const fn is_castle(self) -> bool {
        self.flags() & Move::CASTLE != 0
    }
    #[inline(always)]
    pub const fn is_en_passant(self) -> bool {
        self.flags() & Move::EN_PASSANT != 0
    }
    #[inline(always)]
    pub const fn is_double_push(self) -> bool {
        self.flags() & Move::DOUBLE_PUSH != 0
    }

    /// Long algebraic notation, for example "e2e4" or "e7e8q".
    pub fn uci(self) -> String {
        let mut s = square_name(self.from()) + &square_name(self.to());
        if let Some(k) = self.promotion() {
            s.push(['p', 'n', 'b', 'r', 'q', 'k'][k]);
        }
        s
    }
}

/// A fixed-capacity move list on the stack.
pub struct MoveList {
    moves: [Move; 256],
    len: usize,
}

impl MoveList {
    #[inline(always)]
    pub fn new() -> Self {
        MoveList {
            moves: [Move::NONE; 256],
            len: 0,
        }
    }
    #[inline(always)]
    pub fn push(&mut self, m: Move) {
        self.moves[self.len] = m;
        self.len += 1;
    }
    #[inline(always)]
    pub fn len(&self) -> usize {
        self.len
    }
    #[inline(always)]
    pub fn is_empty(&self) -> bool {
        self.len == 0
    }
    #[inline(always)]
    pub fn as_slice(&self) -> &[Move] {
        &self.moves[..self.len]
    }
    #[inline(always)]
    pub fn as_mut_slice(&mut self) -> &mut [Move] {
        &mut self.moves[..self.len]
    }
}

impl Default for MoveList {
    fn default() -> Self {
        Self::new()
    }
}
