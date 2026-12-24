//! Playing strength on purpose (UCI `Skill Level`, `UCI_LimitStrength`, `UCI_Elo`) and
//! win/draw/loss odds from a score (UCI `UCI_ShowWDL`).
//!
//! A weaker level looks less far ahead, visits fewer nodes and sometimes picks a move other
//! than the best. The last part makes it play varied, human-looking inaccuracies instead of the
//! same shallow game every time.

use crate::search::{SearchLine, MATE_THRESHOLD};

/// Lowest Elo target offered.
pub const MIN_ELO: u32 = 1000;
/// Highest Elo target offered. Above it, use full strength.
pub const MAX_ELO: u32 = 2400;
/// Skill level at which nothing is held back.
pub const MAX_SKILL: u32 = 20;

/// How the engine weakens itself at one skill level.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Skill {
    /// 0 (weakest) ..= 20 (full strength).
    pub level: u32,
}

impl Skill {
    /// Full strength.
    pub const FULL: Skill = Skill { level: MAX_SKILL };

    /// The skill level for a target Elo.
    ///
    /// The mapping is linear between [`MIN_ELO`] and [`MAX_ELO`] and is calibrated against
    /// Stockfish's `UCI_Elo` levels with the Elo gauntlet (`docs/BENCHMARKING.md`). It never
    /// returns full strength.
    pub fn from_elo(elo: u32) -> Skill {
        let e = elo.clamp(MIN_ELO, MAX_ELO);
        let level = ((e - MIN_ELO) as f64 / (MAX_ELO - MIN_ELO) as f64 * (MAX_SKILL - 1) as f64)
            .round() as u32;
        Skill {
            level: level.min(MAX_SKILL - 1),
        }
    }

    /// Whether this level plays at full strength.
    pub fn is_full(self) -> bool {
        self.level >= MAX_SKILL
    }

    /// Lines to search so there is something to choose from.
    pub fn multipv(self) -> usize {
        if self.is_full() {
            1
        } else {
            4
        }
    }

    /// Search depth cap: weaker levels look less far ahead.
    pub fn max_depth(self) -> u32 {
        if self.is_full() {
            64
        } else {
            1 + self.level
        }
    }

    /// Node cap, so a weak level stays weak on a fast machine.
    pub fn max_nodes(self) -> Option<u64> {
        if self.is_full() {
            None
        } else {
            // From 3,200 nodes at level 0, doubling every second level, to 409,600 from level 14.
            Some(400 * 2u64.pow(self.level.min(14) / 2 + 3))
        }
    }

    /// Picks the index of the line to play: sometimes not the best, and more often so at low
    /// levels.
    ///
    /// `lines` are sorted best first, and `random` is any well-mixed 64-bit value.
    pub fn pick(self, lines: &[SearchLine], random: u64) -> usize {
        if self.is_full() || lines.len() < 2 {
            return 0;
        }
        let top = lines[0].score;
        if top.abs() >= MATE_THRESHOLD {
            return 0; // never miss a forced mate on purpose
        }
        // How far apart the candidates are, capped at a pawn. Random pushes scale with it, so a
        // clear best move is still found most of the time.
        let delta = (top - lines[lines.len() - 1].score).min(100);
        let weakness = 120 - 2 * self.level as i32;
        // xorshift64, which must not start at zero.
        let mut rng = random | 1;
        let mut best = 0;
        let mut best_value = i32::MIN;
        for (i, l) in lines.iter().enumerate() {
            rng ^= rng << 13;
            rng ^= rng >> 7;
            rng ^= rng << 17;
            // Each line gets back part of the ground it lost to the best one, plus some noise.
            let push = (weakness * (top - l.score) + delta * (rng % weakness as u64) as i32) / 128;
            let value = l.score + push;
            if value >= best_value {
                best_value = value;
                best = i;
            }
        }
        best
    }
}

/// Win, draw and loss odds in permille for the side whose score this is. They sum to 1000.
///
/// `score` and `material` (see `Board::non_pawn_material`) are in centipawns. The model is
/// logistic in the score, with a spread that narrows as material comes off: the same advantage
/// converts more often in an endgame. The parameters are estimates, to be refitted on gauntlet
/// games.
pub fn wdl(score: i32, material: i32) -> (u32, u32, u32) {
    if score >= MATE_THRESHOLD {
        return (1000, 0, 0);
    }
    if score <= -MATE_THRESHOLD {
        return (0, 0, 1000);
    }
    // material: total non-pawn material on the board in centipawns (0 .. ~6400)
    let m = (material as f64 / 6400.0).clamp(0.0, 1.0);
    let a = 110.0 + 120.0 * m; // the score at which a win is as likely as not
    let b = 45.0 + 35.0 * m; // spread
    let v = score as f64;
    let win = 1.0 / (1.0 + (-(v - a) / b).exp());
    let loss = 1.0 / (1.0 + (-(-v - a) / b).exp());
    let w = (win * 1000.0).round() as u32;
    let l = (loss * 1000.0).round() as u32;
    (w, 1000 - w - l, l)
}
