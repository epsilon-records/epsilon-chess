//! CPU research path. Both searches share the sparse accumulator.
use super::{Board, Features, Model, Move, Row, INPUTS, WIDTH};
use epsilon_engine::{Game, START_FEN};
use std::io::{self, Read};

#[derive(Default, Copy, Clone)]
pub(super) struct Accumulator {
    pieces: [u64; 12],
    sums: [f64; WIDTH],
}
impl Accumulator {
    pub(super) fn refresh(mut self, model: &Model, b: &Board) -> Self {
        for (i, &now) in b.pieces.iter().enumerate() {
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
    fn forward(self, model: &Model, b: &Board) -> (Row, f32) {
        let mut hidden = self.sums.map(|x| x as f32);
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
        (hidden, if b.side == 0 { logit } else { -logit })
    }
    pub(super) fn score(self, model: &Model, b: &Board) -> i32 {
        (self.forward(model, b).1 * 174.).round() as i32
    }
}

fn dot(x: Row, y: Row) -> f32 {
    x.iter().zip(y).map(|(a, b)| a * b).sum()
}

// Promotions have their own source file, destination file, colour and kind.
const ACTIONS: usize = 4096 + 2 * 64 * 4;
fn action(m: Move) -> usize {
    match m.promotion() {
        None => 64 * m.from() + m.to(),
        Some(k) => 4096 + ((m.to() / 56) * 64 + (m.from() % 8) * 8 + m.to() % 8) * 4 + k - 1,
    }
}
const HEADER: &[u8] = b"EPSPUC01";
const VALUE_BYTES: usize = 16 + (INPUTS + 1) * WIDTH * 4;
const SIZE: usize = 16 + VALUE_BYTES + ACTIONS * (WIDTH + 1) * 4;
pub struct Network {
    value: Model,
    policy: Vec<[f32; WIDTH + 1]>,
}
impl Network {
    pub fn new(seed: u64) -> Self {
        Self {
            value: Model::initial(seed),
            policy: vec![[0.; WIDTH + 1]; ACTIONS],
        }
    }
    pub fn encode(&self) -> Vec<u8> {
        let mut data = HEADER.to_vec();
        data.extend(self.value.encode());
        for w in self.policy.iter().flatten() {
            data.extend(w.to_le_bytes());
        }
        data.extend(Model::checksum(&data).to_le_bytes());
        data
    }
    pub fn read(reader: impl Read) -> io::Result<Self> {
        let invalid = || io::Error::new(io::ErrorKind::InvalidData, "invalid policy checkpoint");
        let mut data = Vec::new();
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
    pub fn score(&self, b: &Board) -> i32 {
        self.value.score(b)
    }
    fn priors(&self, h: Row, moves: &[Move]) -> Vec<f32> {
        let mut p: Vec<f32> = moves
            .iter()
            .map(|&m| {
                let row = self.policy[action(m)];
                row[WIDTH] + h.iter().zip(row).map(|(x, w)| x * w).sum::<f32>()
            })
            .collect();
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
    fn learn(&mut self, f: &Features, visits: &[(Move, u32)], white: f32) {
        let (h, _) = self.value.forward(f);
        let moves: Vec<_> = visits.iter().map(|v| v.0).collect();
        let total = visits.iter().map(|v| v.1).sum::<u32>() as f32;
        let mut grad = [0.; WIDTH];
        for (&(m, n), p) in visits.iter().zip(self.priors(h, &moves)) {
            let step = 0.01 * (n as f32 / total - p);
            let row = &mut self.policy[action(m)];
            for i in 0..WIDTH {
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

#[derive(Default)]
struct Node {
    visits: u32,
    edges: Vec<Edge>,
    leaf: f32,
}
struct Edge {
    mv: Move,
    prior: f32,
    sum: f32,
    child: Option<Box<Node>>,
}
impl Edge {
    fn count(&self) -> u32 {
        self.child.as_ref().map_or(0, |c| c.visits)
    }
    fn priority(&self, scale: f32) -> f32 {
        let n = self.count() as f32;
        self.sum / n.max(1.) + scale * self.prior / (1. + n)
    }
}
impl Node {
    fn visit(&mut self, net: &Network, b: &mut Board, acc: Accumulator, depth: u32) -> f32 {
        self.visits += 1;
        if self.visits == 1 {
            let moves = b.legal_moves();
            if moves.is_empty() {
                self.leaf = if b.in_check() { -1. } else { 0. };
            } else if depth == 0
                || !(b.halfmove >= 100 || b.has_insufficient_material() || b.is_repetition())
            {
                let (h, logit) = acc.forward(&net.value, b);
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
            let scale = 1.5 * ((self.visits - 1) as f32).sqrt();
            let e = self
                .edges
                .iter_mut()
                .max_by(|a, b| a.priority(scale).total_cmp(&b.priority(scale)))
                .unwrap();
            b.make(e.mv);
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
        self.leaf
    }
}
pub const MAX_SIMULATIONS: u32 = 8192;
impl Network {
    pub fn search(&self, b: &mut Board, budget: u32, stop: impl Fn() -> bool) -> Vec<(Move, u32)> {
        self.run(b, budget, stop, None)
    }
    fn run(
        &self,
        b: &mut Board,
        budget: u32,
        stop: impl Fn() -> bool,
        noise: Option<&mut u64>,
    ) -> Vec<(Move, u32)> {
        let mut root = Node::default();
        let acc = Accumulator::default().refresh(&self.value, b);
        root.visit(self, b, acc, 0);
        // Mix seeded exponential samples (Dirichlet with alpha one) into
        // training roots only. Even a flat initial policy explores all moves.
        if let Some(seed) = noise {
            let draws: Vec<_> = root
                .edges
                .iter()
                .map(|_| {
                    *seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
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
    /// Discard unfinished games. Only the rules engine assigns labels.
    pub fn train_game(&mut self, seed: &mut u64, budget: u32) -> Option<f32> {
        let mut game = Game::new(START_FEN).unwrap();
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
            assert!(game.play(mv));
            samples.push((features, visits));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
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
                assert!((acc.score(&m, &b) - m.score(&b)).abs() <= 1);
            }
        }
    }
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
    #[test]
    fn learns_both_heads_and_rejects_corruption() {
        let mut net = Network::new(11);
        let mut b = Board::start();
        let f = Features::extract(&b);
        let moves = b.legal_moves();
        let labels: Vec<_> = moves
            .iter()
            .enumerate()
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
