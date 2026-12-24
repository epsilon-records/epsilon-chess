//! Squares, pieces and the compact move encoding.
//!
//! These are deliberately plain integers rather than enums. They index the engine's lookup
//! tables directly, and the hot paths of move generation and search do so millions of times per
//! second.
//!
//! * A square is 0 to 63: a1 is 0, b1 is 1, h1 is 7, a2 is 8 and h8 is 63.
//! * A color is [`WHITE`] or [`BLACK`], so the opponent of `c` is `1 - c`.
//! * A kind is [`PAWN`] to [`KING`], and a piece index is `color * 6 + kind`.

/// A set of squares, one bit per square: bit 0 is a1 and bit 63 is h8.
///
/// Set algebra becomes single instructions: `&` intersects, `|` unites and `count_ones` counts.
/// Shifting left by 8 moves every member one rank towards Black.
pub type Bitboard = u64;

/// Color index of White.
pub const WHITE: usize = 0;
/// Color index of Black.
pub const BLACK: usize = 1;

/// Kind index of a pawn.
pub const PAWN: usize = 0;
/// Kind index of a knight.
pub const KNIGHT: usize = 1;
/// Kind index of a bishop.
pub const BISHOP: usize = 2;
/// Kind index of a rook.
pub const ROOK: usize = 3;
/// Kind index of a queen.
pub const QUEEN: usize = 4;
/// Kind index of a king.
pub const KING: usize = 5;

/// Centipawn material values by kind, used for move ordering, pruning margins and material
/// counts. The king has no material value because it can never be captured.
pub const VALUES: [i32; 6] = [100, 300, 300, 500, 900, 0];

/// The mailbox entry for an empty square. Real piece indices, `color * 6 + kind`, are 0 to 11.
pub const NO_PIECE: u8 = 12;

/// The bitboard holding only square `s`, which must be below 64.
#[inline(always)]
pub const fn bit(s: usize) -> Bitboard {
    1u64 << s
}

/// Algebraic name of a square, for example "e4" for 28.
#[inline(always)]
pub fn square_name(s: usize) -> String {
    let f = (b'a' + (s & 7) as u8) as char;
    let r = (b'1' + (s >> 3) as u8) as char;
    format!("{f}{r}")
}

/// Parses a square name such as "e4". Returns `None` for anything but a lower-case file
/// followed by a rank.
pub fn parse_square(text: &str) -> Option<usize> {
    let b = text.as_bytes();
    if b.len() != 2 || !(b'a'..=b'h').contains(&b[0]) || !(b'1'..=b'8').contains(&b[1]) {
        return None;
    }
    Some(((b[1] - b'1') * 8 + (b[0] - b'a')) as usize)
}

/// A move packed into 18 bits: from (6 bits), to (6), promotion kind + 1 (3), flags (3).
///
/// Zero means "no move". It would decode as a1 to a1, which no piece can play. The encoding has
/// no moving or captured piece, so it is only meaningful together with the position it was
/// generated for. The transposition table relies on the value fitting in 18 bits.
#[derive(Clone, Copy, PartialEq, Eq, Hash, Debug, Default)]
pub struct Move(pub u32);

impl Move {
    /// The null value: no move known, or a passed turn in the board history.
    pub const NONE: Move = Move(0);
    /// Flag for castling, which is encoded as the king's two-square step.
    pub const CASTLE: u32 = 1;
    /// Flag for an en passant capture, where the captured pawn is not on the target square.
    pub const EN_PASSANT: u32 = 2;
    /// Flag for a pawn's two-square advance, which creates an en passant target.
    pub const DOUBLE_PUSH: u32 = 4;

    /// Packs a move. `promotion` is a piece kind and `flags` is a union of the constants above.
    #[inline(always)]
    pub const fn new(from: usize, to: usize, promotion: Option<usize>, flags: u32) -> Move {
        // Promotion is stored with an offset of one so that zero can mean "none".
        let p = match promotion {
            Some(k) => k as u32 + 1,
            None => 0,
        };
        Move(from as u32 | (to as u32) << 6 | p << 12 | flags << 15)
    }

    /// The origin square.
    #[inline(always)]
    pub const fn from(self) -> usize {
        (self.0 & 63) as usize
    }
    /// The destination square. For castling this is where the king lands.
    #[inline(always)]
    pub const fn to(self) -> usize {
        ((self.0 >> 6) & 63) as usize
    }
    /// The kind a pawn promotes to, if this is a promotion.
    #[inline(always)]
    pub const fn promotion(self) -> Option<usize> {
        let p = (self.0 >> 12) & 7;
        if p == 0 {
            None
        } else {
            Some(p as usize - 1)
        }
    }
    /// The flag bits, a union of [`Move::CASTLE`], [`Move::EN_PASSANT`] and
    /// [`Move::DOUBLE_PUSH`].
    #[inline(always)]
    pub const fn flags(self) -> u32 {
        self.0 >> 15
    }
    /// Whether this move castles.
    #[inline(always)]
    pub const fn is_castle(self) -> bool {
        self.flags() & Move::CASTLE != 0
    }
    /// Whether this move captures en passant.
    #[inline(always)]
    pub const fn is_en_passant(self) -> bool {
        self.flags() & Move::EN_PASSANT != 0
    }
    /// Whether this move advances a pawn two squares.
    #[inline(always)]
    pub const fn is_double_push(self) -> bool {
        self.flags() & Move::DOUBLE_PUSH != 0
    }

    /// Long algebraic notation as UCI uses it, for example "e2e4", "e7e8q" or "e1g1" for
    /// castling.
    pub fn uci(self) -> String {
        let mut s = square_name(self.from()) + &square_name(self.to());
        if let Some(k) = self.promotion() {
            s.push(['p', 'n', 'b', 'r', 'q', 'k'][k]);
        }
        s
    }
}

/// A fixed-capacity move list on the stack, which spares the search one heap allocation per
/// node.
///
/// The capacity of 256 leaves room above 218, the most legal moves known in any position
/// reachable by legal play. Unreachable positions with many extra queens can exceed it.
pub struct MoveList {
    /// Storage. Only the first `len` entries are meaningful.
    moves: [Move; 256],
    /// Number of moves pushed so far.
    len: usize,
}

impl MoveList {
    /// Creates an empty list.
    #[inline(always)]
    pub fn new() -> Self {
        MoveList {
            moves: [Move::NONE; 256],
            len: 0,
        }
    }
    /// Appends a move.
    ///
    /// # Panics
    ///
    /// Panics if the list already holds 256 moves.
    #[inline(always)]
    pub fn push(&mut self, m: Move) {
        self.moves[self.len] = m;
        self.len += 1;
    }
    /// The number of moves in the list.
    #[inline(always)]
    pub fn len(&self) -> usize {
        self.len
    }
    /// Whether the list holds no moves.
    #[inline(always)]
    pub fn is_empty(&self) -> bool {
        self.len == 0
    }
    /// The moves pushed so far.
    #[inline(always)]
    pub fn as_slice(&self) -> &[Move] {
        &self.moves[..self.len]
    }
    /// The moves pushed so far, mutable so that move ordering can sort them in place.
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
