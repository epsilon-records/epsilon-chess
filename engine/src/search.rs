//! Alpha-beta with iterative deepening, check extensions, quiescence, killer moves,
//! repetition detection and a checks-only forced-mate search.

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use crate::board::Board;
use crate::eval::evaluate;
use crate::types::*;

pub const MATE: i32 = 1_000_000;
pub const MATE_THRESHOLD: i32 = MATE - 1_000;
pub const INFINITY: i32 = MATE + 1;
const MAX_PLY: usize = 128;

#[derive(Clone, Copy, Debug)]
pub struct Limits {
    pub max_depth: u32,
    pub time: Option<Duration>,
    pub nodes: Option<u64>,
}

impl Limits {
    pub fn depth(d: u32) -> Limits {
        Limits { max_depth: d, time: None, nodes: None }
    }
    pub fn time(t: Duration) -> Limits {
        Limits { max_depth: 64, time: Some(t), nodes: None }
    }
}

#[derive(Clone, Debug)]
pub struct SearchLine {
    pub mv: Move,
    /// Centipawns from the root side's point of view.
    pub score: i32,
    pub pv: Vec<Move>,
    pub depth: u32,
    pub nodes: u64,
}

impl SearchLine {
    /// Moves until mate when the root side mates by force; negative when it is mated.
    pub fn mate_in(&self) -> Option<i32> {
        mate_in(self.score)
    }
}

pub fn mate_in(score: i32) -> Option<i32> {
    if score.abs() < MATE_THRESHOLD {
        return None;
    }
    let moves = (MATE - score.abs() + 1) / 2;
    Some(if score > 0 { moves } else { -moves })
}

const EXACT: u8 = 0;
const LOWER: u8 = 1;
const UPPER: u8 = 2;

#[derive(Clone, Copy, Default)]
struct TtEntry {
    key: u64,
    best: u32,
    score: i32,
    depth: i16,
    bound: u8,
}

/// Positions already searched, by Zobrist hash: depth, score bound and best move.
pub struct TranspositionTable {
    entries: Vec<TtEntry>,
    mask: usize,
}

impl TranspositionTable {
    pub const DEFAULT_MB: usize = 16;

    pub fn new(megabytes: usize) -> Self {
        let wanted = megabytes.max(1) * 1024 * 1024 / std::mem::size_of::<TtEntry>();
        let size = wanted.next_power_of_two() / if wanted.is_power_of_two() { 1 } else { 2 };
        TranspositionTable { entries: vec![TtEntry::default(); size.max(1024)], mask: size.max(1024) - 1 }
    }

    #[inline(always)]
    fn probe(&self, key: u64) -> Option<TtEntry> {
        let e = self.entries[key as usize & self.mask];
        (e.key == key && e.depth > 0).then_some(e)
    }

    #[inline(always)]
    fn store(&mut self, key: u64, depth: i32, score: i32, bound: u8, best: Move, ply: usize) {
        let slot = &mut self.entries[key as usize & self.mask];
        if slot.key == key && i32::from(slot.depth) > depth && bound != EXACT {
            return; // keep a deeper result for the same position
        }
        // Mate scores are stored relative to this node, so they stay right at any ply.
        let score = if score >= MATE_THRESHOLD {
            score + ply as i32
        } else if score <= -MATE_THRESHOLD {
            score - ply as i32
        } else {
            score
        };
        *slot = TtEntry { key, best: best.0, score, depth: depth.clamp(1, i16::MAX as i32) as i16, bound };
    }

    /// Permille of a sample of slots in use, as UCI reports it.
    pub fn hashfull(&self) -> u32 {
        let n = self.entries.len().min(1000);
        (self.entries[..n].iter().filter(|e| e.depth > 0).count() * 1000 / n) as u32
    }

    pub fn clear(&mut self) {
        self.entries.iter_mut().for_each(|e| *e = TtEntry::default());
    }
}

#[inline(always)]
fn score_from_tt(score: i32, ply: usize) -> i32 {
    if score >= MATE_THRESHOLD {
        score - ply as i32
    } else if score <= -MATE_THRESHOLD {
        score + ply as i32
    } else {
        score
    }
}

pub struct Searcher {
    tt: TranspositionTable,
    deadline: Option<Instant>,
    node_limit: Option<u64>,
    pub nodes: u64,
    pub stopped: bool,
    /// Set from outside (UCI "stop") to end the search early.
    pub stop: Arc<AtomicBool>,
    killers: [[Move; 2]; MAX_PLY],
}

impl Searcher {
    pub fn new(limits: &Limits) -> Searcher {
        Searcher {
            deadline: limits.time.map(|t| Instant::now() + t),
            node_limit: limits.nodes,
            nodes: 0,
            stopped: false,
            stop: Arc::new(AtomicBool::new(false)),
            killers: [[Move::NONE; 2]; MAX_PLY],
            tt: TranspositionTable::new(TranspositionTable::DEFAULT_MB),
        }
    }

    #[inline(always)]
    fn out_of_time(&mut self) -> bool {
        if self.stopped {
            return true;
        }
        if self.nodes & 1023 == 0 {
            if self.stop.load(Ordering::Relaxed)
                || self.deadline.is_some_and(|d| Instant::now() >= d)
                || self.node_limit.is_some_and(|n| self.nodes >= n)
            {
                self.stopped = true;
            }
        }
        self.stopped
    }

    // MARK: Ordering

    fn order(&self, b: &Board, moves: &mut [Move], ply: usize, first: Move) {
        let (k0, k1) = if ply < MAX_PLY { (self.killers[ply][0], self.killers[ply][1]) } else { (Move::NONE, Move::NONE) };
        moves.sort_by_cached_key(|&m| {
            let key = if m == first {
                1_000_000
            } else {
                let victim = b.captured(m);
                if victim != NO_PIECE {
                    100_000 + VALUES[victim as usize % 6] * 10 - VALUES[b.mailbox[m.from()] as usize % 6] / 10
                } else if let Some(k) = m.promotion() {
                    90_000 + VALUES[k]
                } else if m == k0 || m == k1 {
                    80_000
                } else {
                    0
                }
            };
            -key
        });
    }

    fn store_killer(&mut self, m: Move, ply: usize) {
        if ply < MAX_PLY && self.killers[ply][0] != m {
            self.killers[ply][1] = self.killers[ply][0];
            self.killers[ply][0] = m;
        }
    }

    // MARK: Alpha-beta

    fn search(&mut self, b: &mut Board, depth: i32, mut alpha: i32, beta: i32, ply: usize, pv: &mut Vec<Move>) -> i32 {
        pv.clear();
        self.nodes += 1;
        if self.out_of_time() {
            return 0;
        }
        if b.halfmove >= 100 || (ply > 0 && b.is_repetition()) {
            return 0;
        }
        let in_check = b.in_check();
        let depth = if in_check && ply < 32 { depth + 1 } else { depth };
        if depth <= 0 {
            return self.quiescence(b, alpha, beta, ply);
        }

        let alpha_start = alpha;
        let key = b.hash;
        let mut tt_move = Move::NONE;
        if let Some(e) = self.tt.probe(key) {
            tt_move = Move(e.best);
            if i32::from(e.depth) >= depth {
                let s = score_from_tt(e.score, ply);
                let cut = match e.bound {
                    EXACT => true,
                    LOWER => s >= beta,
                    _ => s <= alpha,
                };
                if cut {
                    if e.bound == EXACT && tt_move != Move::NONE {
                        pv.push(tt_move);
                    }
                    return s;
                }
            }
        }

        let mut list = MoveList::new();
        b.generate(&mut list, false);
        self.order(b, list.as_mut_slice(), ply, tt_move);
        let mut best = -INFINITY;
        let mut best_move = Move::NONE;
        let mut legal = 0;
        let mut child_pv = Vec::with_capacity(32);
        for &m in list.as_slice() {
            let is_capture = b.captured(m) != NO_PIECE;
            b.make(m);
            if b.left_king_in_check() {
                b.unmake();
                continue;
            }
            legal += 1;
            let score = -self.search(b, depth - 1, -beta, -alpha, ply + 1, &mut child_pv);
            b.unmake();
            if self.stopped {
                return 0;
            }
            if score > best {
                best = score;
                best_move = m;
                if score > alpha {
                    alpha = score;
                    pv.clear();
                    pv.push(m);
                    pv.extend_from_slice(&child_pv);
                    if score >= beta {
                        if !is_capture {
                            self.store_killer(m, ply);
                        }
                        self.tt.store(key, depth, score, LOWER, m, ply);
                        return score;
                    }
                }
            }
        }
        if legal == 0 {
            return if in_check { -(MATE - ply as i32) } else { 0 };
        }
        let bound = if best > alpha_start { EXACT } else { UPPER };
        self.tt.store(key, depth, best, bound, best_move, ply);
        best
    }

    /// Permille of the transposition table in use.
    pub fn hashfull(&self) -> u32 {
        self.tt.hashfull()
    }

    fn quiescence(&mut self, b: &mut Board, mut alpha: i32, beta: i32, ply: usize) -> i32 {
        self.nodes += 1;
        if self.out_of_time() {
            return 0;
        }
        let mut list = MoveList::new();

        if b.in_check() && ply < 64 {
            b.generate(&mut list, false);
            self.order(b, list.as_mut_slice(), ply, Move::NONE);
            let mut legal = 0;
            let mut best = -INFINITY;
            for &m in list.as_slice() {
                b.make(m);
                if b.left_king_in_check() {
                    b.unmake();
                    continue;
                }
                legal += 1;
                let score = -self.quiescence(b, -beta, -alpha, ply + 1);
                b.unmake();
                if self.stopped {
                    return 0;
                }
                if score > best {
                    best = score;
                    if score > alpha {
                        alpha = score;
                        if score >= beta {
                            return score;
                        }
                    }
                }
            }
            return if legal == 0 { -(MATE - ply as i32) } else { best };
        }

        let stand_pat = evaluate(b);
        if stand_pat >= beta {
            return stand_pat;
        }
        alpha = alpha.max(stand_pat);

        b.generate(&mut list, true);
        self.order(b, list.as_mut_slice(), ply, Move::NONE);
        for &m in list.as_slice() {
            let victim = b.captured(m);
            let gain = if victim != NO_PIECE { VALUES[victim as usize % 6] } else { 0 }
                + if m.promotion() == Some(QUEEN) { 800 } else { 0 };
            if stand_pat + gain + 200 < alpha {
                continue; // delta pruning: cannot raise alpha
            }
            b.make(m);
            if b.left_king_in_check() {
                b.unmake();
                continue;
            }
            let score = -self.quiescence(b, -beta, -alpha, ply + 1);
            b.unmake();
            if self.stopped {
                return 0;
            }
            if score >= beta {
                return score;
            }
            alpha = alpha.max(score);
        }
        alpha
    }

    // MARK: Root

    /// Iterative deepening. `report` is called after each completed iteration.
    pub fn best_line(&mut self, b: &mut Board, max_depth: u32, mut report: impl FnMut(&SearchLine)) -> Option<SearchLine> {
        let mut root = b.legal_moves();
        if root.is_empty() {
            return None;
        }
        let mut result: Option<SearchLine> = None;
        let mut child_pv = Vec::with_capacity(64);
        for depth in 1..=max_depth.max(1) {
            let mut alpha = -INFINITY;
            let mut best: Option<(Move, Vec<Move>)> = None;
            let mut scores = Vec::with_capacity(root.len());
            for &m in &root {
                b.make(m);
                let score = -self.search(b, depth as i32 - 1, -INFINITY, -alpha, 1, &mut child_pv);
                b.unmake();
                if self.stopped {
                    break;
                }
                scores.push((m, score));
                if score > alpha {
                    alpha = score;
                    let mut pv = vec![m];
                    pv.extend_from_slice(&child_pv);
                    best = Some((m, pv));
                }
            }
            // A partly searched iteration still counts if its best move beat the previous best.
            if self.stopped {
                if let (Some((m, pv)), Some(prev)) = (best, result.as_ref()) {
                    if m != prev.mv && alpha > prev.score {
                        // The score comes from this partly searched, deeper iteration.
                        result = Some(SearchLine { mv: m, score: alpha, pv, depth, nodes: self.nodes });
                    }
                }
                break;
            }
            let Some((m, pv)) = best else { break };
            let line = SearchLine { mv: m, score: alpha, pv, depth, nodes: self.nodes };
            report(&line);
            result = Some(line);
            // Best move first next time; the rest in order of this iteration's bounds.
            scores.sort_by_key(|&(_, s)| -s);
            let searched: Vec<Move> = scores.iter().map(|&(m, _)| m).collect();
            root.retain(|m| !searched.contains(m));
            let mut next = searched;
            next.append(&mut root);
            root = next;
            if alpha.abs() >= MATE_THRESHOLD {
                break; // a forced mate needs no deeper look
            }
        }
        result
    }

    /// Exact score of one root move at a given depth, from the root side's point of view.
    pub fn score_of(&mut self, b: &mut Board, m: Move, depth: u32) -> (i32, Vec<Move>) {
        let mut child_pv = Vec::new();
        b.make(m);
        let score = -self.search(b, depth as i32 - 1, -INFINITY, INFINITY, 1, &mut child_pv);
        b.unmake();
        let mut pv = vec![m];
        pv.extend(child_pv);
        (score, pv)
    }

    // MARK: Mate search

    /// The shortest forced mate within `max_moves` moves in which every attacking move is a check.
    pub fn mate_by_checks(&mut self, b: &mut Board, max_moves: u32) -> Option<Vec<Move>> {
        for n in 1..=max_moves {
            if let Some(line) = self.attack(b, n) {
                return Some(line);
            }
            if self.stopped {
                return None;
            }
        }
        None
    }

    fn attack(&mut self, b: &mut Board, moves_left: u32) -> Option<Vec<Move>> {
        self.nodes += 1;
        if self.out_of_time() {
            return None;
        }
        let mut list = MoveList::new();
        b.generate(&mut list, false);
        self.order(b, list.as_mut_slice(), 0, Move::NONE);
        for &m in list.as_slice() {
            b.make(m);
            let mut found = None;
            if !b.left_king_in_check() && b.in_check() {
                if !b.has_legal_move() {
                    found = Some(vec![m]);
                } else if moves_left > 1 {
                    if let Some(rest) = self.defend(b, moves_left - 1) {
                        let mut line = vec![m];
                        line.extend(rest);
                        found = Some(line);
                    }
                }
            }
            b.unmake();
            if found.is_some() {
                return found;
            }
            if self.stopped {
                return None;
            }
        }
        None
    }

    /// Every defence must still lose; returns the longest-resisting line.
    fn defend(&mut self, b: &mut Board, moves_left: u32) -> Option<Vec<Move>> {
        let mut longest: Option<Vec<Move>> = None;
        for reply in b.legal_moves() {
            b.make(reply);
            let rest = self.attack(b, moves_left);
            b.unmake();
            let rest = rest?;
            if longest.as_ref().is_none_or(|l| rest.len() + 1 > l.len()) {
                let mut line = vec![reply];
                line.extend(rest);
                longest = Some(line);
            }
        }
        longest
    }
}
