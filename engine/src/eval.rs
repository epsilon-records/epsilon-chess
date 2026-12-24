//! Hand-written evaluation, tapered between middlegame and endgame by the material left.
//!
//! The evaluation estimates a position without looking ahead. It adds up features a player
//! would recognise and returns centipawns. The terms are material, piece-square terms (written
//! as formulas), mobility, pawn structure (doubled, isolated, passed and connected pawns),
//! bishop pair, rooks on open files and the seventh rank, king shelter and attacks on the
//! king's zone, and tempo.
//!
//! Every term is a [`Score`] pair, one value for the middlegame and one for the endgame,
//! because some things change meaning as pieces come off. A king belongs in the corner while
//! queens are on the board and in the center once they are gone. The "phase" measures the
//! remaining pieces and blends the two totals, so the evaluation changes smoothly.
//!
//! Drawish endings (no pawns for the stronger side and a small material edge, or
//! opposite-colored bishops) are scaled toward zero.
//!
//! The values are our own, set by hand and checked with the Elo gauntlet.
//! `docs/classical-audit.md` explains how to read a breakdown.
//!
//! One function, `evaluate_core`, computes everything. [`evaluate`] uses it for the search, and
//! [`detailed_breakdown`] runs the same code with a recorder attached, so an explanation can
//! never disagree with the score that was used.

pub(crate) mod explanation;

use std::sync::OnceLock;

use crate::attacks;
use crate::board::Board;
use crate::types::*;

/// A (middlegame, endgame) pair of centipawn values.
#[derive(Clone, Copy, Default, Debug, PartialEq, Eq)]
pub struct Score(pub i32, pub i32); // (middlegame, endgame)

impl std::ops::Add for Score {
    type Output = Score;
    fn add(self, o: Score) -> Score {
        Score(self.0 + o.0, self.1 + o.1)
    }
}
impl std::ops::AddAssign for Score {
    fn add_assign(&mut self, o: Score) {
        self.0 += o.0;
        self.1 += o.1;
    }
}
impl std::ops::SubAssign for Score {
    fn sub_assign(&mut self, o: Score) {
        self.0 -= o.0;
        self.1 -= o.1;
    }
}
impl std::ops::Mul<i32> for Score {
    type Output = Score;
    fn mul(self, k: i32) -> Score {
        Score(self.0 * k, self.1 * k)
    }
}

/// Shorthand that keeps the tables below readable.
const fn s(mg: i32, eg: i32) -> Score {
    Score(mg, eg)
}

/// Material values by kind. Pawns gain value in the endgame, where they can promote, and minor
/// pieces lose some.
pub const MATERIAL: [Score; 6] = [
    s(90, 115),
    s(330, 300),
    s(345, 315),
    s(480, 530),
    s(980, 960),
    s(0, 0),
];
/// How much each remaining piece counts towards the middlegame, by kind.
const PHASE_WEIGHT: [i32; 6] = [0, 1, 1, 2, 4, 0];
/// The phase with all pieces on the board: 4 knights, 4 bishops, 4 rooks at 2 and 2 queens at 4.
pub const MAX_PHASE: i32 = 24;

/// The light squares, h1 and a8 among them.
const LIGHT: Bitboard = 0x55AA_55AA_55AA_55AA;
/// Bonus for two or more bishops, which together cover both square colors.
const BISHOP_PAIR: Score = s(30, 55);
/// Bonus for a rook on a file without pawns.
const ROOK_OPEN: Score = s(28, 10);
/// Bonus for a rook on a file with enemy pawns only.
const ROOK_SEMI_OPEN: Score = s(13, 8);
/// Bonus for a rook on the seventh rank, where it attacks pawns and confines the king.
const ROOK_SEVENTH: Score = s(10, 22);
/// Penalty for a pair of pawns on one file.
const DOUBLED: Score = s(-10, -22);
/// Penalty for a pawn with no friendly pawn on a neighboring file to defend it.
const ISOLATED: Score = s(-12, -14);
/// Middlegame bonus of a passed pawn by rank, counted from its own side. The growth is steep
/// because each step brings promotion closer.
const PASSED_MG: [i32; 8] = [0, 2, 6, 14, 28, 50, 85, 0];
/// Endgame bonus of a passed pawn by rank.
const PASSED_EG: [i32; 8] = [0, 10, 16, 30, 55, 95, 150, 0];
/// Bonus by rank for a pawn beside or defended by another pawn, the same in both phases.
const CONNECTED: [i32; 8] = [0, 0, 4, 7, 12, 22, 40, 0];
/// Bonus per pawn sheltering the king.
const SHIELD: Score = s(11, 0);
/// Bonus for having the move, since a turn is usually worth something.
pub const TEMPO: i32 = 14;
/// Mobility per reachable square above (or below) a typical count, by kind.
const MOBILITY: [Score; 6] = [s(0, 0), s(4, 4), s(4, 5), s(2, 5), s(1, 3), s(0, 0)];
/// The reachable-square count at which a piece's mobility is neutral, by kind.
const TYPICAL_MOBILITY: [i32; 6] = [0, 4, 6, 6, 12, 0];
/// Weight of an attack on the enemy king's zone, by kind.
const KING_ATTACK_WEIGHT: [i32; 6] = [0, 2, 2, 3, 5, 0];

/// Piece-square terms from White's point of view: `[kind][square]`.
///
/// Formulas are used in place of the usual tables of 64 numbers, so each preference can be read
/// and explained. They are evaluated once, on first use.
fn pst() -> &'static [[Score; 64]; 6] {
    static T: OnceLock<[[Score; 64]; 6]> = OnceLock::new();
    T.get_or_init(|| {
        let mut t = [[Score::default(); 64]; 6];
        for sq in 0..64 {
            let file = (sq & 7) as i32;
            let rank = (sq >> 3) as i32;
            // 0 at the edge .. 3 in the centre, per axis
            let cf = 3 - (2 * file - 7).abs() / 2;
            let cr = 3 - (2 * rank - 7).abs() / 2;
            let centre = cf + cr; // 0 .. 6
            let central_file = file == 3 || file == 4;
            // Pawns: advance, more so in the center. Kingside pawns lose a little once they
            // reach the fourth rank, since they usually shelter the king.
            let mut p_mg = (rank - 1) * 4
                + if central_file {
                    (rank - 1).clamp(0, 3) * 6
                } else {
                    0
                };
            if (file == 5 || file == 6 || file == 7) && rank >= 3 {
                p_mg -= 6;
            }
            let p_eg = (rank - 1) * 9;
            // No pawn can stand on the first or last rank.
            t[PAWN][sq] = s(
                if rank == 0 || rank == 7 { 0 } else { p_mg },
                if rank == 0 || rank == 7 { 0 } else { p_eg },
            );
            // Knights: centre and outposts on ranks 4-6, never on the rim.
            let n = centre * 7 - 18 + if (3..=5).contains(&rank) { 6 } else { 0 };
            t[KNIGHT][sq] = s(n, centre * 5 - 14);
            // Bishops: long diagonals and centre, a little for leaving the back rank.
            let diag = if file == rank || file + rank == 7 {
                8
            } else {
                0
            };
            t[BISHOP][sq] = s(
                centre * 3 + diag - if rank == 0 { 10 } else { 0 },
                centre * 3 - 6,
            );
            // Rooks: the seventh rank (scored elsewhere), central files a little.
            t[ROOK][sq] = s(
                if central_file { 5 } else { 0 } + if file == 0 || file == 7 { -3 } else { 0 },
                0,
            );
            // Queen: modest centralisation, stay home early.
            t[QUEEN][sq] = s(centre * 2 - if rank >= 5 { 4 } else { 0 }, centre * 5 - 12);
            // King: hide in the corner in the middlegame, centralise in the endgame.
            let k_mg = match rank {
                0 => {
                    if file <= 2 || file >= 6 {
                        24
                    } else {
                        0
                    }
                }
                1 => -8,
                _ => -20 - rank * 8,
            };
            t[KING][sq] = s(k_mg, centre * 10 - 28);
        }
        t
    })
}

/// Mirrors a square for Black, so that one table serves both colors. `^ 56` flips the rank and
/// keeps the file.
#[inline(always)]
fn relative(color: usize, sq: usize) -> usize {
    if color == WHITE {
        sq
    } else {
        sq ^ 56
    }
}

/// Middlegame piece-square gain of moving a piece of `kind` for `color`. Move ordering uses it
/// to try sensible quiet moves first.
pub fn pst_gain(color: usize, kind: usize, from: usize, to: usize) -> i32 {
    let t = pst();
    t[kind][relative(color, to)].0 - t[kind][relative(color, from)].0
}

/// The a-file.
const FILE_A: Bitboard = 0x0101_0101_0101_0101;

/// All squares of file `f`, 0 to 7.
#[inline(always)]
fn file_mask(f: usize) -> Bitboard {
    FILE_A << f
}

/// The files beside `f`. The edge files have only one neighbor.
#[inline(always)]
fn adjacent_files(f: usize) -> Bitboard {
    (if f > 0 { file_mask(f - 1) } else { 0 }) | (if f < 7 { file_mask(f + 1) } else { 0 })
}

/// Squares in front of `sq` for `color`, on its file and the files beside it.
///
/// An enemy pawn there could block the pawn or capture it on its way, so a pawn is "passed"
/// when this span has none.
fn passed_span(color: usize, sq: usize) -> Bitboard {
    let f = sq & 7;
    let r = sq >> 3;
    let files = file_mask(f) | adjacent_files(f);
    let ahead = if color == WHITE {
        if r >= 7 {
            0
        } else {
            !0u64 << ((r + 1) * 8)
        }
    } else if r == 0 {
        0
    } else {
        !0u64 >> ((8 - r) * 8)
    };
    files & ahead
}

/// Every square attacked by a set of pawns, computed for all of them at once.
///
/// Shifting by 7 and 9 moves diagonally. Pawns on the edge file are masked out first, since
/// they would otherwise reappear on the far side of the board.
fn pawn_attacks(color: usize, pawns: Bitboard) -> Bitboard {
    let not_a = !FILE_A;
    let not_h = !(FILE_A << 7);
    if color == WHITE {
        ((pawns & not_a) << 7) | ((pawns & not_h) << 9)
    } else {
        ((pawns & not_a) >> 9) | ((pawns & not_h) >> 7)
    }
}

/// The evaluation, broken into terms (for the `eval` command).
///
/// The `[Score; 2]` fields are indexed `[WHITE, BLACK]` and seen from each side's own
/// perspective. `total` is from White's point of view.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Breakdown {
    /// Piece values.
    pub material: [Score; 2],
    /// Piece-square terms.
    pub position: [Score; 2],
    /// Safe squares each piece can reach.
    pub mobility: [Score; 2],
    /// Pawn structure.
    pub pawns: [Score; 2],
    /// Bishop pair and rook placement.
    pub pieces: [Score; 2],
    /// King shelter, less the enemy's attack on the king.
    pub king: [Score; 2],
    /// Middlegame weight, from 0 (only kings and pawns) to [`MAX_PHASE`].
    pub phase: i32,
    /// Endgame scale out of 64; less than 64 marks a drawish ending.
    pub scale: i32,
    /// Tapered and scaled total without the tempo bonus.
    pub total: i32,
}

/// Full deterministic evaluation breakdown using the exact static evaluation terms.
///
/// Per-color `[Score; 2]` fields are indexed `[WHITE, BLACK]` from each side's own perspective
/// (penalties are negative). Scalar totals (`mg`, `eg`, `scaled_eg`, `tempo`, `summary.total`)
/// are from White's point of view. `side_to_move_total` matches `evaluate(b)` from the side to
/// move's point of view.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct DetailedBreakdown {
    /// The six main terms and the total.
    pub summary: Breakdown,
    /// `[color][kind]` parts of `summary.material`.
    pub material_by_piece: [[Score; 6]; 2],
    /// `[color][kind]` parts of `summary.position`.
    pub position_by_piece: [[Score; 6]; 2],
    /// `[color][kind]` parts of `summary.mobility`.
    pub mobility_by_piece: [[Score; 6]; 2],
    /// Part of `summary.pawns`: penalties for pawns sharing a file.
    pub doubled_pawns: [Score; 2],
    /// Part of `summary.pawns`: penalties for pawns without neighbors.
    pub isolated_pawns: [Score; 2],
    /// Part of `summary.pawns`: bonuses for passed pawns.
    pub passed_pawns: [Score; 2],
    /// Part of `summary.pawns`: bonuses for pawns side by side or defended.
    pub connected_pawns: [Score; 2],
    /// Part of `summary.pieces`: bonus for owning two bishops.
    pub bishop_pair: [Score; 2],
    /// Part of `summary.pieces`: rooks on files without pawns.
    pub rook_open_file: [Score; 2],
    /// Part of `summary.pieces`: rooks on files with enemy pawns only.
    pub rook_semi_open_file: [Score; 2],
    /// Part of `summary.pieces`: rooks on the seventh rank.
    pub rook_seventh: [Score; 2],
    /// Part of `summary.king`: pawns in front of the king.
    pub king_shelter: [Score; 2],
    /// Part of `summary.king`: the cost of being attacked, charged to the defender.
    pub king_attacks: [Score; 2],
    /// White's middlegame total less Black's.
    pub mg: i32,
    /// White's endgame total less Black's, before scaling.
    pub eg: i32,
    /// `eg` after endgame scaling.
    pub scaled_eg: i32,
    /// The tempo bonus, positive when White is to move.
    pub tempo: i32,
    /// The score that the search uses.
    pub side_to_move_total: i32,
}

impl DetailedBreakdown {
    /// Verifies that every subterm sums to its bucket total, tapered MG/EG totals match
    /// `summary.total`, and `side_to_move_total` matches `summary.total` plus `tempo`.
    ///
    /// `side` is the side to move in the evaluated position.
    ///
    /// # Errors
    ///
    /// Returns a description of the first disagreement found.
    pub fn check_invariants(&self, side: usize) -> Result<(), String> {
        let sum_piece = |row: &[Score; 6]| -> Score {
            row.iter().copied().fold(Score::default(), |acc, x| acc + x)
        };
        for c in 0..2 {
            if sum_piece(&self.material_by_piece[c]) != self.summary.material[c] {
                return Err(format!(
                    "material_by_piece[{c}] does not sum to summary.material[{c}]"
                ));
            }
            if sum_piece(&self.position_by_piece[c]) != self.summary.position[c] {
                return Err(format!(
                    "position_by_piece[{c}] does not sum to summary.position[{c}]"
                ));
            }
            if sum_piece(&self.mobility_by_piece[c]) != self.summary.mobility[c] {
                return Err(format!(
                    "mobility_by_piece[{c}] does not sum to summary.mobility[{c}]"
                ));
            }
            let pawn_sum = self.doubled_pawns[c]
                + self.isolated_pawns[c]
                + self.passed_pawns[c]
                + self.connected_pawns[c];
            if pawn_sum != self.summary.pawns[c] {
                return Err(format!(
                    "pawn subterms[{c}] ({pawn_sum:?}) != summary.pawns[{c}] ({:?})",
                    self.summary.pawns[c]
                ));
            }
            let piece_sum = self.bishop_pair[c]
                + self.rook_open_file[c]
                + self.rook_semi_open_file[c]
                + self.rook_seventh[c];
            if piece_sum != self.summary.pieces[c] {
                return Err(format!(
                    "piece subterms[{c}] ({piece_sum:?}) != summary.pieces[{c}] ({:?})",
                    self.summary.pieces[c]
                ));
            }
            let king_sum = self.king_shelter[c] + self.king_attacks[c];
            if king_sum != self.summary.king[c] {
                return Err(format!(
                    "king subterms[{c}] ({king_sum:?}) != summary.king[{c}] ({:?})",
                    self.summary.king[c]
                ));
            }
        }
        let buckets = [
            &self.summary.material,
            &self.summary.position,
            &self.summary.mobility,
            &self.summary.pawns,
            &self.summary.pieces,
            &self.summary.king,
        ];
        // Recompute each total from the parts, following the same steps as `evaluate_core`. The
        // integer divisions have to come in the same order to truncate identically.
        let mg: i32 = buckets.iter().map(|v| v[0].0 - v[1].0).sum();
        let eg: i32 = buckets.iter().map(|v| v[0].1 - v[1].1).sum();
        if mg != self.mg || eg != self.eg {
            return Err(format!(
                "mg/eg mismatch: computed ({mg}, {eg}) vs stored ({}, {})",
                self.mg, self.eg
            ));
        }
        if !(0..=MAX_PHASE).contains(&self.summary.phase) {
            return Err(format!(
                "phase {} out of range 0..={MAX_PHASE}",
                self.summary.phase
            ));
        }
        if !matches!(self.summary.scale, 0 | 16 | 32 | 64) {
            return Err(format!("unexpected endgame scale {}", self.summary.scale));
        }
        let scaled_eg = eg * self.summary.scale / 64;
        if scaled_eg != self.scaled_eg {
            return Err(format!(
                "scaled_eg mismatch: {scaled_eg} vs {}",
                self.scaled_eg
            ));
        }
        let total =
            (mg * self.summary.phase + scaled_eg * (MAX_PHASE - self.summary.phase)) / MAX_PHASE;
        if total != self.summary.total {
            return Err(format!(
                "tapered total mismatch: {total} vs {}",
                self.summary.total
            ));
        }
        let expected_tempo = if side == WHITE { TEMPO } else { -TEMPO };
        if self.tempo != expected_tempo {
            return Err(format!(
                "tempo mismatch: {} vs {expected_tempo}",
                self.tempo
            ));
        }
        let expected_stm = if side == WHITE {
            total + TEMPO
        } else {
            -total + TEMPO
        };
        if self.side_to_move_total != expected_stm {
            return Err(format!(
                "side_to_move_total mismatch: {} vs {expected_stm}",
                self.side_to_move_total
            ));
        }
        Ok(())
    }

    /// Formats a deterministic single-line JSON breakdown for audit and regression checks. The
    /// audit script and the `evaljson` command rely on these key names.
    pub fn to_json(&self, b: &Board) -> String {
        fn pair_json(name: &str, v: &[Score; 2]) -> String {
            format!(
                "\"{name}\":{{\"white\":[{},{}],\"black\":[{},{}],\"net\":[{},{}]}}",
                v[0].0,
                v[0].1,
                v[1].0,
                v[1].1,
                v[0].0 - v[1].0,
                v[0].1 - v[1].1
            )
        }
        let side_name = if b.side == WHITE { "white" } else { "black" };
        let terms = [
            pair_json("material", &self.summary.material),
            pair_json("position", &self.summary.position),
            pair_json("mobility", &self.summary.mobility),
            pair_json("pawns", &self.summary.pawns),
            pair_json("pieces", &self.summary.pieces),
            pair_json("king", &self.summary.king),
            pair_json("doubledPawns", &self.doubled_pawns),
            pair_json("isolatedPawns", &self.isolated_pawns),
            pair_json("passedPawns", &self.passed_pawns),
            pair_json("connectedPawns", &self.connected_pawns),
            pair_json("bishopPair", &self.bishop_pair),
            pair_json("rookOpenFile", &self.rook_open_file),
            pair_json("rookSemiOpenFile", &self.rook_semi_open_file),
            pair_json("rookSeventh", &self.rook_seventh),
            pair_json("kingShelter", &self.king_shelter),
            pair_json("kingAttacks", &self.king_attacks),
        ];
        format!(
            "{{\"fen\":\"{}\",\"sideToMove\":\"{}\",\"evalKind\":\"classical-only\",\"phase\":{},\"maxPhase\":{},\"scale\":{},\"mg\":{},\"eg\":{},\"scaledEg\":{},\"whiteTotal\":{},\"tempo\":{},\"sideToMoveEval\":{},\"terms\":{{{}}}}}",
            b.to_fen(),
            side_name,
            self.summary.phase,
            MAX_PHASE,
            self.summary.scale,
            self.mg,
            self.eg,
            self.scaled_eg,
            self.summary.total,
            self.tempo,
            self.side_to_move_total,
            terms.join(",")
        )
    }
}

/// Receives each term as `evaluate_core` computes it.
///
/// The search passes `()`, whose empty methods compile away, so recording details costs the
/// search nothing. `c` is the color the term belongs to.
trait EvalSink {
    /// Material value of one piece.
    fn material(&mut self, c: usize, kind: usize, score: Score);
    /// Piece-square value of one piece.
    fn position(&mut self, c: usize, kind: usize, score: Score);
    /// Mobility of one piece.
    fn mobility(&mut self, c: usize, kind: usize, score: Score);
    /// A rook on an open file.
    fn rook_open_file(&mut self, c: usize, score: Score);
    /// A rook on a semi-open file.
    fn rook_semi_open_file(&mut self, c: usize, score: Score);
    /// A rook on the seventh rank.
    fn rook_seventh(&mut self, c: usize, score: Score);
    /// The bishop pair.
    fn bishop_pair(&mut self, c: usize, score: Score);
    /// One pawn that shares its file with another.
    fn doubled_pawn(&mut self, c: usize, score: Score);
    /// One isolated pawn.
    fn isolated_pawn(&mut self, c: usize, score: Score);
    /// One passed pawn.
    fn passed_pawn(&mut self, c: usize, score: Score);
    /// One connected pawn.
    fn connected_pawn(&mut self, c: usize, score: Score);
    /// Pawns in front of the king.
    fn king_shelter(&mut self, c: usize, score: Score);
    /// An attack on the king of `defender`. `penalty` is positive and counts against that side.
    fn king_attack(&mut self, defender: usize, penalty: Score);
}

/// Records nothing. Used by the search.
impl EvalSink for () {
    #[inline(always)]
    fn material(&mut self, _: usize, _: usize, _: Score) {}
    #[inline(always)]
    fn position(&mut self, _: usize, _: usize, _: Score) {}
    #[inline(always)]
    fn mobility(&mut self, _: usize, _: usize, _: Score) {}
    #[inline(always)]
    fn rook_open_file(&mut self, _: usize, _: Score) {}
    #[inline(always)]
    fn rook_semi_open_file(&mut self, _: usize, _: Score) {}
    #[inline(always)]
    fn rook_seventh(&mut self, _: usize, _: Score) {}
    #[inline(always)]
    fn bishop_pair(&mut self, _: usize, _: Score) {}
    #[inline(always)]
    fn doubled_pawn(&mut self, _: usize, _: Score) {}
    #[inline(always)]
    fn isolated_pawn(&mut self, _: usize, _: Score) {}
    #[inline(always)]
    fn passed_pawn(&mut self, _: usize, _: Score) {}
    #[inline(always)]
    fn connected_pawn(&mut self, _: usize, _: Score) {}
    #[inline(always)]
    fn king_shelter(&mut self, _: usize, _: Score) {}
    #[inline(always)]
    fn king_attack(&mut self, _: usize, _: Score) {}
}

/// Adds each term to the matching field.
impl EvalSink for DetailedBreakdown {
    fn material(&mut self, c: usize, kind: usize, score: Score) {
        self.material_by_piece[c][kind] += score;
    }
    fn position(&mut self, c: usize, kind: usize, score: Score) {
        self.position_by_piece[c][kind] += score;
    }
    fn mobility(&mut self, c: usize, kind: usize, score: Score) {
        self.mobility_by_piece[c][kind] += score;
    }
    fn rook_open_file(&mut self, c: usize, score: Score) {
        self.rook_open_file[c] += score;
    }
    fn rook_semi_open_file(&mut self, c: usize, score: Score) {
        self.rook_semi_open_file[c] += score;
    }
    fn rook_seventh(&mut self, c: usize, score: Score) {
        self.rook_seventh[c] += score;
    }
    fn bishop_pair(&mut self, c: usize, score: Score) {
        self.bishop_pair[c] += score;
    }
    fn doubled_pawn(&mut self, c: usize, score: Score) {
        self.doubled_pawns[c] += score;
    }
    fn isolated_pawn(&mut self, c: usize, score: Score) {
        self.isolated_pawns[c] += score;
    }
    fn passed_pawn(&mut self, c: usize, score: Score) {
        self.passed_pawns[c] += score;
    }
    fn connected_pawn(&mut self, c: usize, score: Score) {
        self.connected_pawns[c] += score;
    }
    fn king_shelter(&mut self, c: usize, score: Score) {
        self.king_shelter[c] += score;
    }
    fn king_attack(&mut self, defender: usize, penalty: Score) {
        self.king_attacks[defender] -= penalty;
    }
}

/// Score from the side to move's point of view, in centipawns. This is the function the search
/// calls.
pub fn evaluate(b: &Board) -> i32 {
    let d = breakdown(b);
    if b.side == WHITE {
        d.total + TEMPO
    } else {
        -d.total + TEMPO
    }
}

/// The evaluation with its main terms, from White's point of view.
pub fn breakdown(b: &Board) -> Breakdown {
    evaluate_core(b, &mut ())
}

/// The evaluation with every subterm recorded.
pub fn detailed_breakdown(b: &Board) -> DetailedBreakdown {
    let mut d = DetailedBreakdown::default();
    let summary = evaluate_core(b, &mut d);
    let parts = [
        &summary.material,
        &summary.position,
        &summary.mobility,
        &summary.pawns,
        &summary.pieces,
        &summary.king,
    ];
    d.mg = parts.iter().map(|p| p[0].0 - p[1].0).sum();
    d.eg = parts.iter().map(|p| p[0].1 - p[1].1).sum();
    d.scaled_eg = d.eg * summary.scale / 64;
    d.tempo = if b.side == WHITE { TEMPO } else { -TEMPO };
    d.side_to_move_total = if b.side == WHITE {
        summary.total + TEMPO
    } else {
        -summary.total + TEMPO
    };
    d.summary = summary;
    d
}

/// Computes the evaluation and reports each term to `sink`.
fn evaluate_core<S: EvalSink>(b: &Board, sink: &mut S) -> Breakdown {
    let t = pst();
    let occ = b.occupied();
    let mut d = Breakdown::default();
    let mut phase = 0;
    let pawns = [b.pieces[PAWN], b.pieces[6 + PAWN]];
    let pawn_att = [pawn_attacks(WHITE, pawns[0]), pawn_attacks(BLACK, pawns[1])];
    let king_sq = [b.king_square(WHITE), b.king_square(BLACK)];
    // The king's zone is its square and the squares around it.
    let king_zone = [
        attacks::KING_ATTACKS[king_sq[0]] | crate::types::bit(king_sq[0]),
        attacks::KING_ATTACKS[king_sq[1]] | crate::types::bit(king_sq[1]),
    ];
    // `attack_units[c]` weighs color c's attacks on the other king's zone, and `attackers[c]`
    // counts the pieces taking part.
    let mut attack_units = [0i32; 2]; // attacks by color c on the other king
    let mut attackers = [0i32; 2];

    for c in 0..2 {
        let them = 1 - c;
        for kind in 0..6 {
            let mut bb = b.pieces[c * 6 + kind];
            phase += PHASE_WEIGHT[kind] * bb.count_ones() as i32;
            while bb != 0 {
                let sq = bb.trailing_zeros() as usize;
                bb &= bb - 1;
                d.material[c] += MATERIAL[kind];
                sink.material(c, kind, MATERIAL[kind]);
                let pst_score = t[kind][relative(c, sq)];
                d.position[c] += pst_score;
                sink.position(c, kind, pst_score);
                // Pawn and king attacks are handled by the pawn and shelter terms.
                let att = match kind {
                    KNIGHT => attacks::KNIGHT[sq],
                    BISHOP => attacks::bishop(sq, occ),
                    ROOK => attacks::rook(sq, occ),
                    QUEEN => attacks::bishop(sq, occ) | attacks::rook(sq, occ),
                    _ => 0,
                };
                if (KNIGHT..=QUEEN).contains(&kind) {
                    // Squares covered by enemy pawns do not count: a piece going there would be
                    // lost for a pawn.
                    let safe = att & !b.by_color[c] & !pawn_att[them];
                    let mob_score =
                        MOBILITY[kind] * (safe.count_ones() as i32 - TYPICAL_MOBILITY[kind]);
                    d.mobility[c] += mob_score;
                    sink.mobility(c, kind, mob_score);
                    // The zone count uses every attacked square, defended or not.
                    let hits = (att & king_zone[them]).count_ones() as i32;
                    if hits > 0 {
                        attackers[c] += 1;
                        attack_units[c] += KING_ATTACK_WEIGHT[kind] * hits;
                    }
                }
                if kind == ROOK {
                    let f = file_mask(sq & 7);
                    if f & pawns[c] == 0 {
                        if f & pawns[them] == 0 {
                            d.pieces[c] += ROOK_OPEN;
                            sink.rook_open_file(c, ROOK_OPEN);
                        } else {
                            d.pieces[c] += ROOK_SEMI_OPEN;
                            sink.rook_semi_open_file(c, ROOK_SEMI_OPEN);
                        }
                    }
                    let seventh = if c == WHITE { 6 } else { 1 };
                    let their_back = if c == WHITE { 7 } else { 0 };
                    // The seventh rank only matters with something to attack: a king shut in on
                    // its back rank, or pawns still at home.
                    if sq >> 3 == seventh
                        && (king_sq[them] >> 3 == their_back
                            || (pawns[them] & (0xFFu64 << (seventh * 8))) != 0)
                    {
                        d.pieces[c] += ROOK_SEVENTH;
                        sink.rook_seventh(c, ROOK_SEVENTH);
                    }
                }
            }
        }
        if b.pieces[c * 6 + BISHOP].count_ones() >= 2 {
            d.pieces[c] += BISHOP_PAIR;
            sink.bishop_pair(c, BISHOP_PAIR);
        }

        // Pawn structure.
        let mut bb = pawns[c];
        while bb != 0 {
            let sq = bb.trailing_zeros() as usize;
            bb &= bb - 1;
            let f = sq & 7;
            // Rank as seen by the pawn's own side, from 0 to 7.
            let rr = if c == WHITE { sq >> 3 } else { 7 - (sq >> 3) };
            if (file_mask(f) & pawns[c]).count_ones() > 1 {
                let sc = Score(DOUBLED.0 / 2, DOUBLED.1 / 2); // counted once per pawn on the file
                d.pawns[c] += sc;
                sink.doubled_pawn(c, sc);
            }
            if adjacent_files(f) & pawns[c] == 0 {
                d.pawns[c] += ISOLATED;
                sink.isolated_pawn(c, ISOLATED);
            }
            // Passed: no enemy pawn can stop it, and it is the front one of any friendly pawns
            // on its file.
            if passed_span(c, sq) & pawns[them] == 0
                && passed_span(c, sq) & file_mask(f) & pawns[c] == 0
            {
                let mut bonus = Score(PASSED_MG[rr], PASSED_EG[rr]);
                // Harder to stop when the square in front is free and the enemy king is far.
                let front = if c == WHITE {
                    sq + 8
                } else {
                    sq.wrapping_sub(8)
                };
                if front < 64 && occ & crate::types::bit(front) != 0 {
                    bonus.1 -= PASSED_EG[rr] / 3;
                }
                // King distance in moves: the larger of the file and rank differences.
                let dist = |a: usize, b: usize| {
                    ((a & 7) as i32 - (b & 7) as i32)
                        .abs()
                        .max(((a >> 3) as i32 - (b >> 3) as i32).abs())
                };
                if front < 64 {
                    let defender = dist(front, king_sq[them]);
                    let escort = dist(front, king_sq[c]);
                    // A distant enemy king helps twice as much as a near friendly king, and
                    // both matter more as the pawn advances.
                    bonus.1 += (defender * 2 - escort) * rr as i32;
                    // A bishop can stop a single file from a distance. With only a knight for
                    // support, favor bringing the king to the blockade square over keeping it
                    // in the center. The conditions select endings with king, knight and pawns
                    // on one file against king and bishop.
                    if pawns[them] == 0
                        && pawns[c] & !file_mask(f) == 0
                        && (occ & !pawns[c]).count_ones() == 4
                        && b.pieces[c * 6 + KNIGHT] != 0
                        && b.pieces[them * 6 + BISHOP] != 0
                    {
                        bonus.1 += 20 * (defender - escort);
                        // Attacking the bishop can buy a tempo for doubled passers. Against a
                        // lone pawn the bishop can instead sacrifice itself for the last pawn
                        // to draw.
                        let knight = b.pieces[c * 6 + KNIGHT].trailing_zeros() as usize;
                        if pawns[c].count_ones() > 1
                            && attacks::KNIGHT[knight] & b.pieces[them * 6 + BISHOP] != 0
                        {
                            bonus.1 += TEMPO;
                        }
                    }
                }
                d.pawns[c] += bonus;
                sink.passed_pawn(c, bonus);
            }
            // Connected: a neighbor on the same rank, or one rank behind where it defends this
            // pawn.
            let neighbours = adjacent_files(f) & pawns[c];
            let rank_bb = 0xFFu64 << ((sq >> 3) * 8);
            let behind = if c == WHITE {
                rank_bb >> 8
            } else {
                rank_bb << 8
            };
            if neighbours & (rank_bb | behind) != 0 {
                let sc = Score(CONNECTED[rr], CONNECTED[rr]);
                d.pawns[c] += sc;
                sink.connected_pawn(c, sc);
            }
        }

        // King shelter: own pawns on the three files around the king, one or two ranks ahead.
        let k = king_sq[c];
        let kf = k & 7;
        let files = file_mask(kf) | adjacent_files(kf);
        let kr = k >> 3;
        // Two ranks in front of the king, clipped at the edge of the board.
        let ahead = if c == WHITE {
            (0xFFFFu64 << ((kr + 1).min(7) * 8)) & if kr >= 6 { 0xFFu64 << 56 } else { !0 }
        } else {
            (0xFFFFu64 << (kr.saturating_sub(2) * 8)) & ((1u64 << (kr * 8)) - 1)
        };
        let shelter = SHIELD * (files & ahead & pawns[c]).count_ones().min(3) as i32;
        d.king[c] += shelter;
        sink.king_shelter(c, shelter);
    }
    // King attacks: quadratic in the attack weight, because attackers working together are far
    // more dangerous than each alone. A single piece, or an attack without a queen, rarely
    // mates and is not counted.
    for c in 0..2 {
        if attackers[c] >= 2 && b.pieces[c * 6 + QUEEN] != 0 {
            let units = attack_units[c];
            let penalty = Score(units * units / 4 + units * 3, units * 2);
            d.king[1 - c] -= penalty;
            sink.king_attack(1 - c, penalty);
        }
    }

    // Promotions can push the sum past the starting material, so cap it.
    d.phase = phase.min(MAX_PHASE);
    let total = |v: &[Score; 2]| v[0].0 - v[1].0;
    let total_eg = |v: &[Score; 2]| v[0].1 - v[1].1;
    let parts = [
        &d.material,
        &d.position,
        &d.mobility,
        &d.pawns,
        &d.pieces,
        &d.king,
    ];
    let mg: i32 = parts.iter().map(|p| total(p)).sum();
    let eg: i32 = parts.iter().map(|p| total_eg(p)).sum();

    // Endgame scaling (out of 64). An advantage that cannot be converted is worth little,
    // whatever the terms add up to.
    let strong = if eg >= 0 { WHITE } else { BLACK };
    let mut scale = 64;
    let non_pawn = |c: usize| -> i32 {
        (KNIGHT..=QUEEN)
            .map(|k| MATERIAL[k].1 * b.pieces[c * 6 + k].count_ones() as i32)
            .sum()
    };
    // Without pawns, an edge of at most a minor piece rarely wins. Below a rook in total there
    // is not even enough to force mate.
    if pawns[strong] == 0 && non_pawn(strong) - non_pawn(1 - strong) <= MATERIAL[BISHOP].1 {
        scale = if non_pawn(strong) < MATERIAL[ROOK].1 {
            0
        } else {
            16
        };
    } else {
        // With one bishop each on opposite colors, the defender can blockade on squares the
        // other bishop never reaches, so even extra pawns often do not win.
        let only_bishops = |c: usize| {
            b.pieces[c * 6 + KNIGHT] | b.pieces[c * 6 + ROOK] | b.pieces[c * 6 + QUEEN] == 0
        };
        let wb = b.pieces[BISHOP];
        let bb = b.pieces[6 + BISHOP];
        if only_bishops(WHITE)
            && only_bishops(BLACK)
            && wb.count_ones() == 1
            && bb.count_ones() == 1
            && ((wb & LIGHT != 0) != (bb & LIGHT != 0))
        {
            scale = 32;
        }
    }
    d.scale = scale;
    let eg = eg * scale / 64;
    // Blend the two totals by phase.
    d.total = (mg * d.phase + eg * (MAX_PHASE - d.phase)) / MAX_PHASE;
    d
}
