//! Playing strength on purpose (UCI `Skill Level`, `UCI_LimitStrength`, `UCI_Elo`) and
//! win/draw/loss odds from a score (UCI `UCI_ShowWDL`).

use crate::search::{SearchLine, MATE_THRESHOLD};

pub const MIN_ELO: u32 = 1000;
pub const MAX_ELO: u32 = 2400;
pub const MAX_SKILL: u32 = 20;

/// How the engine weakens itself at one skill level.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Skill {
    /// 0 (weakest) ..= 20 (full strength).
    pub level: u32,
}

impl Skill {
    pub const FULL: Skill = Skill { level: MAX_SKILL };

    /// The skill level for a target Elo. The mapping is linear between MIN_ELO and MAX_ELO and is
    /// calibrated against Stockfish's UCI_Elo levels with the Elo gauntlet (docs/BENCHMARKING.md).
    pub fn from_elo(elo: u32) -> Skill {
        let e = elo.clamp(MIN_ELO, MAX_ELO);
        let level = ((e - MIN_ELO) as f64 / (MAX_ELO - MIN_ELO) as f64 * (MAX_SKILL - 1) as f64)
            .round() as u32;
        Skill {
            level: level.min(MAX_SKILL - 1),
        }
    }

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
            Some(400 * 2u64.pow(self.level.min(14) / 2 + 3))
        }
    }

    /// Picks among the best lines, sometimes not the best, more often at low levels.
    /// `random` is any well-mixed 64-bit value.
    pub fn pick(self, lines: &[SearchLine], random: u64) -> usize {
        if self.is_full() || lines.len() < 2 {
            return 0;
        }
        let top = lines[0].score;
        if top.abs() >= MATE_THRESHOLD {
            return 0; // never miss a forced mate on purpose
        }
        let delta = (top - lines[lines.len() - 1].score).min(100);
        let weakness = 120 - 2 * self.level as i32;
        let mut rng = random | 1;
        let mut best = 0;
        let mut best_value = i32::MIN;
        for (i, l) in lines.iter().enumerate() {
            rng ^= rng << 13;
            rng ^= rng >> 7;
            rng ^= rng << 17;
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

/// Win, draw and loss odds in permille for the side whose score this is.
/// A logistic model in the score whose spread narrows as material comes off: the same
/// advantage converts more often in an endgame. The parameters are estimates, to be refitted
/// on gauntlet games.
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
