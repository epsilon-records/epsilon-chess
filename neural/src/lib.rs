//! Experimental learned evaluation for Epsilon, kept in its own crate so that the main engine
//! stays classical and explainable.
//!
//! The first version is deliberately tiny. A position becomes a short list of active yes/no
//! inputs ([`Features`]). Each input owns a row of eight weights; the rows of all active inputs
//! are added, each sum is clipped to -1..1, and a weighted total gives one number: the logit
//! (log-odds) that White wins. [`Model`] holds the weights, learns them and stores them.
//!
//! * [`search()`] is a plain alpha-beta search over that evaluation.
//! * [`policy`] adds move probabilities and a Monte Carlo tree search.
//!
//! Neither search has the classical engine's selective pruning, quiescence search or shared
//! transposition table. Without a model, [`search()`] runs the classical engine instead.

use epsilon_engine::Board;
pub mod policy;
use policy::Accumulator;

/// Version of the feature encoding and network shape. The trainer also puts it in its cache
/// keys.
pub const VERSION: u8 = 1;
/// First bytes of a model file. A changed format needs a new value.
const MAGIC: &[u8] = b"EPSNET01";
/// Number of possible inputs: 12 piece kinds times 64 squares, 2 sides to move, 16 combinations
/// of castling rights, and 65 en passant states (none, or one of 64 squares).
const INPUTS: usize = 768 + 2 + 16 + 65;
/// Number of hidden units, and so of weights in a row.
const WIDTH: usize = 8;
/// One value per hidden unit.
type Row = [f32; WIDTH];
/// The empty sum.
const ZERO: Row = [0.; WIDTH];

/// The active inputs of one position, as sorted-by-construction input numbers.
///
/// Positions that differ only in clocks or history give equal features. The ordering has no
/// chess meaning; it lets features be the key of an ordered map, which makes training order
/// reproducible.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Debug)]
pub struct Features {
    /// Input numbers; only the first `len` count, and the rest stay zero so that derived
    /// equality works. At most 64 pieces plus side, castling and en passant are active.
    ids: [u16; 67],
    /// Number of active inputs.
    len: usize,
}

impl Features {
    /// Lists the active inputs of a position.
    pub fn extract(b: &Board) -> Self {
        let mut f = Self {
            ids: [0; 67],
            len: 0,
        };
        let mut push = |id: usize| {
            f.ids[f.len] = id as u16;
            f.len += 1;
        };
        for (piece, mut bits) in b.pieces.iter().copied().enumerate() {
            // Visit the set bits from low to high; `bits & (bits - 1)` clears the lowest one.
            while bits != 0 {
                push(piece * 64 + bits.trailing_zeros() as usize);
                bits &= bits - 1;
            }
        }
        // Exactly one input of each remaining group is active. `en_passant` is -1 for none, so
        // adding one maps it to 0..=64.
        push(768 + b.side);
        push(770 + b.castling as usize);
        push(786 + (b.en_passant + 1) as usize);
        f
    }
    /// The used part of the list.
    fn active(&self) -> &[u16] {
        &self.ids[..self.len]
    }
}

/// The network's weights.
pub struct Model {
    /// One row of weights per input.
    rows: Vec<Row>,
    /// Weight of each hidden unit in the logit.
    output: Row,
}

impl Model {
    /// Creates an untrained network whose predictions are all one half.
    ///
    /// The rows get small random values from `seed`, so that hidden units differ and can learn
    /// different things. The output weights start at zero, which makes every initial logit
    /// zero.
    pub fn initial(mut seed: u64) -> Self {
        // A linear congruential generator is enough here and makes a seed reproducible
        // everywhere. The top 16 bits, its best ones, give a value in -0.1..0.1.
        let mut random = || {
            seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
            ((seed >> 48) as f32 / 65536. - 0.5) * 0.2
        };
        let rows = (0..INPUTS)
            .map(|_| std::array::from_fn(|_| random()))
            .collect();
        Self { rows, output: ZERO }
    }

    /// Runs the network. Returns the clipped hidden values and White's logit.
    fn forward(&self, f: &Features) -> (Row, f32) {
        let mut hidden = ZERO;
        for &id in f.active() {
            let row = &self.rows[id as usize];
            for i in 0..WIDTH {
                hidden[i] += row[i];
            }
        }
        let mut logit = 0.;
        // Clipping is the only non-linear step. Without it the network would be a plain sum of
        // piece-square values.
        for (x, w) in hidden.iter_mut().zip(self.output) {
            *x = x.clamp(-1., 1.);
            logit += *x * w;
        }
        (hidden, logit)
    }

    /// Evaluates a position in centipawns for the side to move, the convention that negamax
    /// needs.
    pub fn score(&self, b: &Board) -> i32 {
        // 174 is about 400 / ln 10: the usual Elo-style scale on which 400 points mean odds of
        // ten to one.
        let cp = (self.forward(&Features::extract(b)).1 * 174.).round() as i32;
        if b.side == 0 {
            cp
        } else {
            -cp
        }
    }

    /// Predicted score for White, from 0 (loss) to 1 (win): the logistic function of the logit.
    pub fn predict(&self, f: &Features) -> f32 {
        1. / (1. + (-self.forward(f).1).exp())
    }

    /// Makes one step of stochastic gradient descent on the logistic cross-entropy loss.
    ///
    /// `target` is White's result: 1 for a win, 0.5 for a draw, 0 for a loss. `rate` scales the
    /// step.
    pub fn update(&mut self, f: &Features, target: f32, rate: f32) {
        let (hidden, logit) = self.forward(f);
        // For this loss, the derivative with respect to the logit is simply prediction minus
        // target.
        let step = rate * (target - 1. / (1. + (-logit).exp()));
        for (i, &x) in hidden.iter().enumerate() {
            // A clipped unit does not react to small weight changes, so its rows have no
            // gradient.
            if x.abs() < 1. {
                for &id in f.active() {
                    self.rows[id as usize][i] += step * self.output[i];
                }
            }
            // Update the output weight last: the rows above need its old value.
            self.output[i] += step * x;
        }
    }

    /// 64-bit FNV-1a hash. It detects accidental corruption, including changes that leave every
    /// weight finite, but not deliberate tampering.
    fn checksum(data: &[u8]) -> u64 {
        data.iter().fold(0xcbf29ce484222325, |h, &b| {
            (h ^ b as u64).wrapping_mul(1099511628211)
        })
    }

    /// Serialises the model: magic, all weights as little-endian `f32` (rows, then output),
    /// checksum.
    pub fn encode(&self) -> Vec<u8> {
        let mut bytes = MAGIC.to_vec();
        for w in self.rows.iter().flatten().chain(&self.output) {
            bytes.extend(w.to_le_bytes());
        }
        bytes.extend(Self::checksum(&bytes).to_le_bytes());
        bytes
    }

    /// Reads a model written by [`Model::encode`].
    ///
    /// Returns `None` for a wrong length, magic or checksum, and for weights that are not
    /// finite or lie outside -8..=8.
    pub fn load(data: &[u8]) -> Option<Self> {
        // Four bytes per weight; the output weights count as one more row.
        let end = MAGIC.len() + (INPUTS + 1) * WIDTH * 4;
        if data.len() != end + 8
            || !data.starts_with(MAGIC)
            || data[end..] != Self::checksum(&data[..end]).to_le_bytes()
        {
            return None;
        }
        let mut model = Self {
            rows: vec![ZERO; INPUTS],
            output: ZERO,
        };
        // Same order as in `encode`.
        for (w, chunk) in model
            .rows
            .iter_mut()
            .flatten()
            .chain(&mut model.output)
            .zip(data[MAGIC.len()..end].as_chunks::<4>().0)
        {
            *w = f32::from_le_bytes(*chunk);
            if !w.is_finite() || w.abs() > 8. {
                return None;
            }
        }
        Some(model)
    }
}

use epsilon_engine::{
    search::{SearchControl, TranspositionTable},
    Move, SearchLine, Searcher,
};
use std::sync::{atomic::Ordering, Arc};

/// Score of a mate at the root. The classical engine uses a different, larger value, so scores
/// of the two searches must not be mixed.
const MATE: i32 = 30_000;
/// Deepest search in plies. It also bounds recursion.
pub const MAX_DEPTH: u32 = 64;

/// Converts a mate score to signed moves until mate, from the root player's perspective; `None`
/// for an ordinary score.
///
/// Only the neural search uses this scale. A mate score is 30,000 minus the plies to mate. A
/// winning line ends on an odd ply and a losing one on an even ply, so rounding up counts the
/// moves of the mating side.
pub fn neural_mate_in(score: i32) -> Option<i32> {
    let plies = MATE.checked_sub(score.checked_abs()?)?;
    (0..=MAX_DEPTH as i32)
        .contains(&plies)
        .then(|| score.signum() * ((plies + 1) / 2))
}

/// State of one alpha-beta search. This package owns its search so that the audited engine
/// needs no evaluator hooks.
struct Search<'a> {
    /// The network that scores the leaves.
    model: &'a Model,
    /// Stop flag and clock, shared with the host.
    control: Arc<SearchControl>,
    /// Positions visited so far, over all iterations.
    nodes: u64,
    /// Time limit, if any.
    time: Option<std::time::Duration>,
    /// Best line found from each ply. Entry 0 is the principal variation.
    pv: Vec<Vec<Move>>,
}

impl Search<'_> {
    /// Searches `depth` more plies and returns the score for the side to move, or `None` when
    /// stopped.
    ///
    /// `ply` is the distance from the root. `alpha` and `beta` bound the scores that can still
    /// matter: once a move reaches `beta`, the opponent would avoid this position, so the
    /// remaining moves are skipped. `acc` holds the piece sums of the current position.
    ///
    /// Every level undoes its own move before passing `None` on, so `b` is always restored.
    fn negamax(
        &mut self,
        b: &mut Board,
        depth: usize,
        ply: usize,
        mut alpha: i32,
        beta: i32,
        acc: Accumulator,
    ) -> Option<i32> {
        self.nodes += 1;
        // Clear the old line first. A leaf or a draw must not leave moves of an earlier
        // position behind.
        self.pv[ply].clear();
        if self.control.stop.load(Ordering::Relaxed)
            || self.time.is_some_and(|t| self.control.elapsed() >= t)
        {
            return None;
        }
        // A leaf only needs to know whether any legal move exists, which is cheaper than
        // listing them all.
        let mut moves = if depth == 0 {
            Vec::new()
        } else {
            b.legal_moves()
        };
        if (depth == 0 && !b.has_legal_move()) || (depth > 0 && moves.is_empty()) {
            // Mate or stalemate. Adding the ply makes a quicker mate score higher for the
            // winner.
            return Some(if b.in_check() { -MATE + ply as i32 } else { 0 });
        }
        // These draws are not checked at the root, where a move is wanted in any case.
        // Checkmate, tested above, takes precedence over the fifty-move rule.
        if ply > 0 && (b.halfmove >= 100 || b.has_insufficient_material() || b.is_repetition()) {
            return Some(0);
        }
        if depth == 0 {
            return Some(acc.score(self.model, b));
        }
        // Try captures and promotions first, since `false` sorts before `true`. Strong moves
        // early allow more cutoffs.
        moves.sort_unstable_by_key(|m| {
            !(m.promotion().is_some()
                || m.is_en_passant()
                || b.mailbox[m.to()] != epsilon_engine::types::NO_PIECE)
        });
        // Below every real score, including being mated.
        let mut best = -32000;
        for m in moves {
            b.make(m);
            let result = self.negamax(
                b,
                depth - 1,
                ply + 1,
                -beta,
                -alpha,
                acc.refresh(self.model, b),
            );
            // Undo the move before `?` below can return, so that a stopped search leaves the
            // board unchanged.
            b.unmake();
            let score = -result?;
            if score > best {
                best = score;
                // New best line: this move followed by the child's line.
                let (parent, child) = self.pv.split_at_mut(ply + 1);
                parent[ply].clear();
                parent[ply].push(m);
                parent[ply].extend_from_slice(&child[0]);
            }
            alpha = alpha.max(score);
            if alpha >= beta {
                break;
            }
        }
        Some(best)
    }
}

/// Searches a position and returns the chosen move, or `None` if there is no legal move.
///
/// With a model, the depth grows one ply at a time until `limits.max_depth`, a stop request,
/// the time limit, or a forced mate; `report` receives each finished depth. An unfinished depth
/// is discarded. Other limits, such as nodes, are not used.
///
/// Without a model, a classical search with a 1 MiB table runs to the same depth, with whatever
/// limits `control` holds.
pub fn search(
    b: &mut Board,
    model: Option<&Model>,
    limits: &epsilon_engine::Limits,
    control: Arc<SearchControl>,
    mut report: impl FnMut(&SearchLine),
) -> Option<Move> {
    // Fall back to the first legal move if not even depth one completes.
    let mut best = b.legal_moves().first().copied()?;
    let depth = limits.max_depth.clamp(1, MAX_DEPTH);
    let Some(model) = model else {
        let mut engine = Searcher::with_table(Arc::new(TranspositionTable::new(1)), control);
        return Some(engine.best_line(b, depth, report).map_or(best, |l| l.mv));
    };
    let mut s = Search {
        model,
        control,
        time: limits.time,
        nodes: 0,
        pv: vec![Vec::new(); depth as usize + 1],
    };
    let root = Accumulator::default().refresh(model, b);
    for d in 1..=depth {
        let Some(score) = s.negamax(b, d as usize, 0, -32000, 32000, root) else {
            break;
        };
        best = s.pv[0][0];
        report(&SearchLine {
            mv: best,
            score,
            pv: s.pv[0].clone(),
            depth: d,
            nodes: s.nodes,
        });
        // A deeper search cannot improve on a mate that full-width search has proved.
        if neural_mate_in(score).is_some() {
            break;
        }
    }
    Some(best)
}

#[cfg(test)]
mod tests {
    use super::*;
    use epsilon_engine::START_FEN;

    /// Training towards a White win raises the prediction, saving keeps the weights, and the
    /// score changes sign with the side to move.
    #[test]
    fn fit_roundtrip_and_perspective() {
        let mut b = Board::from_fen(START_FEN).unwrap();
        let f = Features::extract(&b);
        let mut m = Model::initial(17);
        for _ in 0..50 {
            m.update(&f, 1., 0.05);
        }
        assert!(m.predict(&f) > 0.5);
        // Equal turn embeddings isolate negamax sign from the learned tempo.
        m.rows[769] = m.rows[768];
        let loaded = Model::load(&m.encode()).unwrap();
        let score = m.score(&b);
        assert!(score > 0);
        b.side = 1;
        assert_eq!(loaded.score(&b), -score);
    }

    /// Truncated, altered and non-finite models are refused.
    #[test]
    fn invalid_models() {
        let mut m = Model::initial(1);
        let mut bytes = m.encode();
        assert!(Model::load(&bytes[1..]).is_none());
        // Change a weight without updating the checksum.
        bytes[100] ^= 1;
        assert!(Model::load(&bytes).is_none());
        // Here the checksum is right, so only the check for finite weights can refuse.
        m.output[0] = f32::NAN;
        assert!(Model::load(&m.encode()).is_none());
    }
}
