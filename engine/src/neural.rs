//! Epsilon v1. Sparse input rows, eight clipped linear units and a White outcome logit.
use crate::Board;

pub const VERSION: u8 = 1;
const MAGIC: &[u8] = b"EPSNET01";
const INPUTS: usize = 768 + 2 + 16 + 65;
const WIDTH: usize = 8;
type Row = [f32; WIDTH];
const ZERO: Row = [0.; WIDTH];

#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Debug)]
pub struct Features {
    ids: [u16; 67],
    len: usize,
}

impl Features {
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
            while bits != 0 {
                push(piece * 64 + bits.trailing_zeros() as usize);
                bits &= bits - 1;
            }
        }
        push(768 + b.side);
        push(770 + b.castling as usize);
        push(786 + (b.en_passant + 1) as usize);
        f
    }
    fn active(&self) -> &[u16] {
        &self.ids[..self.len]
    }
}

pub struct Model {
    rows: Vec<Row>,
    output: Row,
}

impl Model {
    pub fn initial(mut seed: u64) -> Self {
        let mut random = || {
            seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
            ((seed >> 48) as f32 / 65536. - 0.5) * 0.2
        };
        let rows = (0..INPUTS)
            .map(|_| std::array::from_fn(|_| random()))
            .collect();
        Self { rows, output: ZERO }
    }

    fn forward(&self, f: &Features) -> (Row, f32) {
        let mut hidden = ZERO;
        for &id in f.active() {
            let row = &self.rows[id as usize];
            for i in 0..WIDTH {
                hidden[i] += row[i];
            }
        }
        let mut logit = 0.;
        for (x, w) in hidden.iter_mut().zip(self.output) {
            *x = x.clamp(-1., 1.);
            logit += *x * w;
        }
        (hidden, logit)
    }

    pub fn score(&self, b: &Board) -> i32 {
        let cp = (self.forward(&Features::extract(b)).1 * 174.).round() as i32;
        if b.side == 0 {
            cp
        } else {
            -cp
        }
    }

    pub fn predict(&self, f: &Features) -> f32 {
        1. / (1. + (-self.forward(f).1).exp())
    }

    /// SGD on logistic cross entropy with fractional draw targets.
    pub fn update(&mut self, f: &Features, target: f32, rate: f32) {
        let (hidden, logit) = self.forward(f);
        let step = rate * (target - 1. / (1. + (-logit).exp()));
        for (i, &x) in hidden.iter().enumerate() {
            if x.abs() < 1. {
                for &id in f.active() {
                    self.rows[id as usize][i] += step * self.output[i];
                }
            }
            self.output[i] += step * x;
        }
    }

    // Detect accidental corruption, including changes to finite weights.
    fn checksum(data: &[u8]) -> u64 {
        data.iter().fold(0xcbf29ce484222325, |h, &b| {
            (h ^ b as u64).wrapping_mul(1099511628211)
        })
    }

    pub fn encode(&self) -> Vec<u8> {
        let mut bytes = MAGIC.to_vec();
        for w in self.rows.iter().flatten().chain(&self.output) {
            bytes.extend(w.to_le_bytes());
        }
        bytes.extend(Self::checksum(&bytes).to_le_bytes());
        bytes
    }

    pub fn load(data: &[u8]) -> Option<Self> {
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
        for (w, chunk) in model
            .rows
            .iter_mut()
            .flatten()
            .chain(&mut model.output)
            .zip(data[MAGIC.len()..end].chunks_exact(4))
        {
            *w = f32::from_le_bytes(chunk.try_into().ok()?);
            if !w.is_finite() || w.abs() > 8. {
                return None;
            }
        }
        Some(model)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::START_FEN;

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

    #[test]
    fn invalid_models() {
        let mut m = Model::initial(1);
        let mut bytes = m.encode();
        assert!(Model::load(&bytes[1..]).is_none());
        bytes[100] ^= 1;
        assert!(Model::load(&bytes).is_none());
        m.output[0] = f32::NAN;
        assert!(Model::load(&m.encode()).is_none());
    }
}
