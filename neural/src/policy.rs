//! Self-play research: a network that also proposes moves, and the tree search that uses and
//! trains it.
//!
//! The method follows the AlphaZero idea at a very small scale. A [`Network`] gives each
//! position a value and each legal move a prior probability. A Monte Carlo tree search (PUCT)
//! spends its visits on moves that look good or have hardly been tried. Its visit counts are
//! better judgements than the raw priors, so training pulls the priors towards the counts, and
//! the value towards the results of the games.
//!
//! Everything runs on one CPU thread and depends only on the seed. The alpha-beta search in the
//! crate root shares the `Accumulator` defined here.

use super::{Board, Features, Model, Move, Row, INPUTS, WIDTH};
use epsilon_engine::{Game, START_FEN};
use std::io::{self, Read};

/// Sums of the weight rows of all pieces on the board, kept up to date incrementally.
///
/// A move changes at most four piece-square inputs, so updating the sums is much cheaper than
/// adding some thirty rows again. It is a small `Copy` value: each search level keeps its own,
/// and undoing a move needs no work.
#[derive(Default, Copy, Clone)]
pub(super) struct Accumulator {
    /// The piece bitboards that `sums` describes.
    pieces: [u64; 12],
    /// One sum per hidden unit. `f64` keeps the rounding of repeated additions and subtractions
    /// far below the `f32` precision of the weights.
    sums: [f64; WIDTH],
}
impl Accumulator {
    /// Returns the sums for `b`, applying only the differences from the position held so far.
    /// From the default value it computes them from scratch.
    pub(super) fn refresh(mut self, model: &Model, b: &Board) -> Self {
        for (i, &now) in b.pieces.iter().enumerate() {
            // Bits that differ are pieces that appeared on or left a square.
            let mut delta = self.pieces[i] ^ now;
            while delta != 0 {
                let sq = delta.trailing_zeros() as usize;
                let sign = if now & (1 << sq) != 0 { 1. } else { -1. };
                for (sum, w) in self.sums.iter_mut().zip(model.rows[i * 64 + sq]) {
                    *sum += sign * f64::from(w);
                }
                delta &= delta - 1;
            }
        }
        self.pieces = b.pieces;
        self
    }
    /// Finishes the network for `b`. Returns the hidden values and the logit for the side to
    /// move.
    ///
    /// The accumulator must have been refreshed for the same position.
    fn forward(self, model: &Model, b: &Board) -> (Row, f32) {
        let mut hidden = self.sums.map(|x| x as f32);
        // Side, castling and en passant: one input each, cheap enough to add every time. The
        // numbers match `Features::extract`.
        for id in [
            768 + b.side,
            770 + b.castling as usize,
            786 + (b.en_passant + 1) as usize,
        ] {
            for (x, w) in hidden.iter_mut().zip(model.rows[id]) {
                *x += w;
            }
        }
        let hidden = hidden.map(|x| x.clamp(-1., 1.));
        let logit = dot(hidden, model.output);
        // The network predicts for White; the searches need the mover's view.
        (hidden, if b.side == 0 { logit } else { -logit })
    }
    /// Centipawn score for the side to move, on the scale of `Model::score`.
    pub(super) fn score(self, model: &Model, b: &Board) -> i32 {
        (self.forward(model, b).1 * 174.).round() as i32
    }
}

/// Dot product.
fn dot(x: Row, y: Row) -> f32 {
    x.iter().zip(y).map(|(a, b)| a * b).sum()
}

/// Number of policy outputs: every pair of squares, plus promotions with their own destination
/// file, source file, colour and piece.
const ACTIONS: usize = 4096 + 2 * 64 * 4;
/// Policy output of a move. Castling and en passant are identified by the king's or pawn's
/// squares.
fn action(m: Move) -> usize {
    match m.promotion() {
        None => 64 * m.from() + m.to(),
        // `to / 56` is 1 on the last rank and 0 on the first, which tells White from Black.
        // Promotion kinds run from knight (1) to queen (4).
        Some(k) => 4096 + ((m.to() / 56) * 64 + (m.from() % 8) * 8 + m.to() % 8) * 4 + k - 1,
    }
}

/// First bytes of a checkpoint.
const HEADER: &[u8] = b"EPSPUC01";
/// Size of the embedded value model: magic, weights and checksum.
const VALUE_BYTES: usize = 16 + (INPUTS + 1) * WIDTH * 4;
/// Exact checkpoint size: header, value model, policy weights and checksum.
const SIZE: usize = 16 + VALUE_BYTES + ACTIONS * (WIDTH + 1) * 4;
/// A value model plus a move policy that reads the same hidden values.
pub struct Network {
    /// Predicts the result.
    value: Model,
    /// For each action, a weight per hidden unit and, last, a bias.
    policy: Vec<[f32; WIDTH + 1]>,
}
impl Network {
    /// Creates an untrained network. All policy weights are zero, so every legal move is
    /// equally likely at first.
    pub fn new(seed: u64) -> Self {
        Self {
            value: Model::initial(seed),
            policy: vec![[0.; WIDTH + 1]; ACTIONS],
        }
    }
    /// Serialises the network: header, value model, policy weights as little-endian `f32`,
    /// checksum.
    pub fn encode(&self) -> Vec<u8> {
        let mut data = HEADER.to_vec();
        data.extend(self.value.encode());
        for w in self.policy.iter().flatten() {
            data.extend(w.to_le_bytes());
        }
        data.extend(Model::checksum(&data).to_le_bytes());
        data
    }
    /// Reads a checkpoint written by [`Network::encode`].
    ///
    /// # Errors
    ///
    /// Returns the reader's error, or `InvalidData` if the size, header, a checksum or a weight
    /// is wrong.
    pub fn read(reader: impl Read) -> io::Result<Self> {
        let invalid = || io::Error::new(io::ErrorKind::InvalidData, "invalid policy checkpoint");
        let mut data = Vec::new();
        // One byte beyond the valid size reveals an oversized file without reading all of it.
        reader.take(SIZE as u64 + 1).read_to_end(&mut data)?;
        if data.len() != SIZE
            || !data.starts_with(HEADER)
            || data[SIZE - 8..] != Model::checksum(&data[..SIZE - 8]).to_le_bytes()
        {
            return Err(invalid());
        }
        let value = Model::load(&data[8..8 + VALUE_BYTES]).ok_or_else(invalid)?;
        let mut policy = vec![[0.; WIDTH + 1]; ACTIONS];
        for (w, bytes) in policy
            .iter_mut()
            .flatten()
            .zip(data[8 + VALUE_BYTES..SIZE - 8].as_chunks::<4>().0)
        {
            *w = f32::from_le_bytes(*bytes);
            if !w.is_finite() || w.abs() > 8. {
                return Err(invalid());
            }
        }
        Ok(Self { value, policy })
    }
    /// Static value in centipawns for the side to move.
    pub fn score(&self, b: &Board) -> i32 {
        self.value.score(b)
    }
    /// Turns hidden values into a probability for each move (softmax over the legal moves
    /// only). `moves` must not be empty.
    fn priors(&self, h: Row, moves: &[Move]) -> Vec<f32> {
        let mut p: Vec<f32> = moves
            .iter()
            .map(|&m| {
                let row = self.policy[action(m)];
                row[WIDTH] + h.iter().zip(row).map(|(x, w)| x * w).sum::<f32>()
            })
            .collect();
        // Subtracting the largest value keeps the exponentials in range and does not change the
        // ratios.
        let max = p.iter().copied().fold(f32::NEG_INFINITY, f32::max);
        for x in &mut p {
            *x = (*x - max).exp();
        }
        let total: f32 = p.iter().sum();
        for x in &mut p {
            *x /= total;
        }
        p
    }
    /// Trains on one position with the search's visit counts and the game result for White.
    fn learn(&mut self, f: &Features, visits: &[(Move, u32)], white: f32) {
        let (h, _) = self.value.forward(f);
        let moves: Vec<_> = visits.iter().map(|v| v.0).collect();
        let total = visits.iter().map(|v| v.1).sum::<u32>() as f32;
        // Collects the policy's gradient for the shared rows. It is applied only at the end, so
        // that the value update below works on the hidden values it computes itself.
        let mut grad = [0.; WIDTH];
        for (&(m, n), p) in visits.iter().zip(self.priors(h, &moves)) {
            // Difference between the searched share of visits and the predicted probability:
            // the gradient of cross entropy over a softmax. 0.01 is the learning rate.
            let step = 0.01 * (n as f32 / total - p);
            let row = &mut self.policy[action(m)];
            for i in 0..WIDTH {
                // As in `Model::update`, clipped units pass no gradient on, and the gradient
                // needs the weight from before its own update.
                if h[i].abs() < 1. {
                    grad[i] += step * row[i];
                }
                row[i] += step * h[i];
            }
            row[WIDTH] += step;
        }
        self.value.update(f, white, 0.01);
        for &id in f.active() {
            for (w, g) in self.value.rows[id as usize].iter_mut().zip(grad) {
                *w += g;
            }
        }
    }
}

/// A position in the search tree.
#[derive(Default)]
struct Node {
    /// How often the search has reached this position, including the visit that evaluated it.
    visits: u32,
    /// Legal moves with their statistics. Empty before the first visit, when the game is over
    /// or drawn here, and at the depth limit.
    edges: Vec<Edge>,
    /// Value found on the first visit, for the side to move: -1 is a loss, 0 a draw, 1 a win.
    leaf: f32,
}

/// A move from a node.
struct Edge {
    /// The move.
    mv: Move,
    /// Probability from the policy, with noise at a training root.
    prior: f32,
    /// Sum of the results of all visits, for the side that plays the move.
    sum: f32,
    /// Position after the move, created on its first visit.
    child: Option<Box<Node>>,
}
impl Edge {
    /// Number of visits to the move.
    fn count(&self) -> u32 {
        self.child.as_ref().map_or(0, |c| c.visits)
    }
    /// PUCT value: the average result so far plus a bonus that is high for likely moves and
    /// falls as a move is visited.
    fn priority(&self, scale: f32) -> f32 {
        let n = self.count() as f32;
        self.sum / n.max(1.) + scale * self.prior / (1. + n)
    }
}
impl Node {
    /// Runs one simulation through this node and returns its result for the side to move.
    ///
    /// The first visit evaluates the position and lists its moves. Each later one follows the
    /// most promising move and adds the result from below to it. `acc` must match `b`, which is
    /// restored before returning.
    fn visit(&mut self, net: &Network, b: &mut Board, acc: Accumulator, depth: u32) -> f32 {
        self.visits += 1;
        if self.visits == 1 {
            let moves = b.legal_moves();
            if moves.is_empty() {
                // The side to move is mated, or it is stalemate.
                self.leaf = if b.in_check() { -1. } else { 0. };
            } else if depth == 0
                || !(b.halfmove >= 100 || b.has_insufficient_material() || b.is_repetition())
            {
                // The root is searched even if a draw could be claimed there, since the caller
                // wants a move. A drawn child keeps the value 0 and gets no moves.
                let (h, logit) = acc.forward(&net.value, b);
                // tanh(logit / 2) equals 2p - 1 for the win probability p, which maps 0..1 to -1..1.
                self.leaf = (logit * 0.5).tanh();
                if depth < super::MAX_DEPTH {
                    self.edges = net
                        .priors(h, &moves)
                        .into_iter()
                        .zip(moves)
                        .map(|(prior, mv)| Edge {
                            mv,
                            prior,
                            sum: 0.,
                            child: None,
                        })
                        .collect();
                }
            }
        } else if !self.edges.is_empty() {
            // 1.5 is the exploration constant. The square root lets the bonus of neglected
            // moves grow slowly with the visits to this node.
            let scale = 1.5 * ((self.visits - 1) as f32).sqrt();
            let e = self
                .edges
                .iter_mut()
                .max_by(|a, b| a.priority(scale).total_cmp(&b.priority(scale)))
                .unwrap();
            b.make(e.mv);
            // The child reports for the opponent, hence the sign.
            let score = -e.child.get_or_insert_with(Default::default).visit(
                net,
                b,
                acc.refresh(&net.value, b),
                depth + 1,
            );
            b.unmake();
            e.sum += score;
            return score;
        }
        // First visit, or a node without moves, whose value never changes.
        self.leaf
    }
}

/// Most simulations per search. It bounds the memory of the tree.
pub const MAX_SIMULATIONS: u32 = 8192;
impl Network {
    /// Searches a position and returns every legal move with its visit count; the most visited
    /// move is the choice.
    ///
    /// Stops after `budget` simulations (at most [`MAX_SIMULATIONS`]) or when `stop`, asked
    /// before each one, returns true. Stopped at once, all counts are zero. The list is empty
    /// only if there is no legal move; a root that is already drawn is still searched.
    pub fn search(&self, b: &mut Board, budget: u32, stop: impl Fn() -> bool) -> Vec<(Move, u32)> {
        self.run(b, budget, stop, None)
    }
    /// The search behind [`Network::search`]. With `noise`, a random state, it perturbs the
    /// root priors for training.
    fn run(
        &self,
        b: &mut Board,
        budget: u32,
        stop: impl Fn() -> bool,
        noise: Option<&mut u64>,
    ) -> Vec<(Move, u32)> {
        let mut root = Node::default();
        let acc = Accumulator::default().refresh(&self.value, b);
        // This visit only evaluates and expands the root, so it is not part of the budget.
        root.visit(self, b, acc, 0);
        // Mix seeded exponential samples (normalised, they follow a Dirichlet distribution with
        // alpha one) into training roots only. Every move then gets a chance, even if the
        // policy has learned to ignore it.
        if let Some(seed) = noise {
            let draws: Vec<_> = root
                .edges
                .iter()
                .map(|_| {
                    *seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
                    // Minus the logarithm of a uniform number is exponentially distributed.
                    // Adding a half keeps the number above zero.
                    -(((*seed >> 32) as f64 + 0.5) / 4294967296.).ln() as f32
                })
                .collect();
            let total: f32 = draws.iter().sum();
            for (edge, x) in root.edges.iter_mut().zip(draws) {
                edge.prior = 0.75 * edge.prior + 0.25 * x / total;
            }
        }
        for _ in 0..budget.min(MAX_SIMULATIONS) {
            if root.edges.is_empty() || stop() {
                break;
            }
            root.visit(self, b, acc, 0);
        }
        root.edges.iter().map(|e| (e.mv, e.count())).collect()
    }
    /// Plays one game against itself and learns from it.
    ///
    /// Returns White's score (1, 0.5 or 0), or `None` for a game still undecided after 512
    /// plies, which is discarded. Only the rules engine assigns results; the network never
    /// labels its own positions. `seed` advances with every random choice, so passing it on
    /// continues a run exactly.
    pub fn train_game(&mut self, seed: &mut u64, budget: u32) -> Option<f32> {
        let mut game = Game::new(START_FEN).unwrap();
        // Learning waits until the result is known, so the network stays the same during a
        // game.
        let mut samples: Vec<(Features, Vec<(Move, u32)>)> = Vec::new();
        loop {
            if let Some(result) = game.result() {
                let white = match result.winner() {
                    Some(0) => 1.,
                    Some(_) => 0.,
                    None => 0.5,
                };
                for (features, visits) in samples {
                    self.learn(&features, &visits, white);
                }
                return Some(white);
            }
            if samples.len() >= 512 {
                return None;
            }
            let features = Features::extract(game.current());
            let visits = self.run(
                game.current_mut(),
                budget.clamp(1, MAX_SIMULATIONS),
                || false,
                Some(seed),
            );
            // Pick a move at random in proportion to its visits, for varied games. The
            // multiplication maps 32 random bits to 0..total.
            *seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
            let total = visits.iter().map(|v| v.1).sum::<u32>();
            let mut draw = (((*seed >> 32) * u64::from(total)) >> 32) as u32;
            let &(mv, _) = visits
                .iter()
                .find(|(_, n)| {
                    if draw < *n {
                        return true;
                    }
                    draw -= *n;
                    false
                })
                .unwrap();
            // The move came from the legal list, so the game must accept it.
            assert!(game.play(mv));
            samples.push((features, visits));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    /// Updating the sums move by move gives the same as computing them anew, through en
    /// passant, castling and promotion.
    #[test]
    fn incremental_matches_refresh() {
        let mut m = Model::initial(4);
        m.output = [1.; WIDTH];
        for (fen, line) in [
            (START_FEN, "e2e4 a7a6 e4e5 d7d5 e5d6"),
            ("r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1", "e1g1 e8c8"),
            ("4k3/P7/8/8/8/8/8/4K3 w - - 0 1", "a7a8n"),
        ] {
            let mut b = Board::from_fen(fen).unwrap();
            let mut acc = Accumulator::default().refresh(&m, &b);
            for uci in line.split_whitespace() {
                let mv = b.parse_uci(uci).unwrap();
                b.make(mv);
                acc = acc.refresh(&m, &b);
                let fresh = Accumulator::default().refresh(&m, &b);
                assert_eq!(acc.sums, fresh.sums);
                // The two paths round in different precision, so a centipawn of difference is
                // allowed.
                assert!((acc.score(&m, &b) - m.score(&b)).abs() <= 1);
            }
        }
    }
    /// The search finds mate in one for either colour even with an untrained network, and
    /// leaves the board unchanged.
    #[test]
    fn both_sides_choose_mate() {
        for fen in [
            "7k/8/5KQ1/8/8/8/8/8 w - - 0 1",
            "8/8/8/8/8/5kq1/8/7K b - - 0 1",
        ] {
            let mut b = Board::from_fen(fen).unwrap();
            let net = Network::new(1);
            let visits = net.search(&mut b, 128, || false);
            assert_eq!(b.to_fen(), fen);
            assert_eq!(visits.iter().map(|v| v.1).sum::<u32>(), 128);
            let mv = visits.iter().max_by_key(|v| v.1).unwrap().0;
            b.make(mv);
            assert!(b.in_check() && !b.has_legal_move());
            assert!(net.search(&mut b, 1, || false).is_empty());
        }
    }
    /// Promotions to different pieces are different actions, and an immediate stop still
    /// returns all moves, unvisited.
    #[test]
    fn promotion_actions_and_stop() {
        let mut b = Board::from_fen("4k3/P7/8/8/8/8/7p/4K3 w - - 0 1").unwrap();
        let moves = b.legal_moves();
        let visits = Network::new(2).search(&mut b, 50, || true);
        let mut ids = std::collections::BTreeSet::new();
        assert_eq!(moves.len(), visits.len());
        for (m, n) in visits {
            assert!(moves.contains(&m) && ids.insert(action(m)));
            assert_eq!(n, 0);
        }
    }
    /// One training step moves the value and the policy the right way; a checkpoint survives a
    /// round trip, and damaged ones are refused.
    #[test]
    fn learns_both_heads_and_rejects_corruption() {
        let mut net = Network::new(11);
        let mut b = Board::start();
        let f = Features::extract(&b);
        let moves = b.legal_moves();
        let labels: Vec<_> = moves
            .iter()
            .enumerate()
            // All visits went to the first move.
            .map(|(i, &m)| (m, u32::from(i == 0)))
            .collect();
        net.learn(&f, &labels, 1.);
        assert!(net.value.predict(&f) > 0.5);
        let p = net.priors(net.value.forward(&f).0, &moves);
        assert!(p[0] > p[1] && (p.iter().sum::<f32>() - 1.).abs() < 1e-5);
        let mut bytes = net.encode();
        assert_eq!(Network::read(bytes.as_slice()).unwrap().encode(), bytes);
        bytes[SIZE - 9] ^= 1;
        assert!(Network::read(bytes.as_slice()).is_err());
        assert!(Network::read(&bytes[..100]).is_err());
    }
}
