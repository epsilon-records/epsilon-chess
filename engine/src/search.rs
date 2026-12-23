//! Principal-variation search with iterative deepening and aspiration windows.
//!
//! Pruning and reductions: transposition-table cutoffs, null move, reverse futility,
//! razoring, ProbCut, futility, late-move pruning, SEE pruning, late-move reductions and
//! internal iterative reductions. Extensions: check and singular extensions (with multi-cut).
//! Move ordering: TT move, captures by MVV and capture history, killers, counter-moves,
//! and quiets by butterfly and continuation histories. A pawn-structure correction history
//! adjusts the static evaluation. Several threads can search together (lazy SMP) through
//! a shared, lock-free transposition table.

use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, OnceLock};
use std::time::{Duration, Instant};

use crate::board::Board;
use crate::eval::evaluate;
use crate::types::*;

pub const MATE: i32 = 1_000_000;
pub const MATE_THRESHOLD: i32 = MATE - 1_000;
pub const INFINITY: i32 = MATE + 1;
/// Scores at or beyond this come from tablebases: a won (or lost) position, not a mate in N.
pub const TB_WIN: i32 = MATE_THRESHOLD - 1_000;
pub const MAX_PLY: usize = 128;

#[derive(Clone, Copy, Debug)]
pub struct Limits {
    pub max_depth: u32,
    pub time: Option<Duration>,
    pub nodes: Option<u64>,
}

impl Limits {
    pub fn depth(d: u32) -> Limits {
        Limits {
            max_depth: d,
            time: None,
            nodes: None,
        }
    }
    pub fn time(t: Duration) -> Limits {
        Limits {
            max_depth: 64,
            time: Some(t),
            nodes: None,
        }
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

// MARK: Transposition table

const NONE_BOUND: u8 = 0;
const EXACT: u8 = 3;
const LOWER: u8 = 1;
const UPPER: u8 = 2;

#[derive(Clone, Copy)]
struct TtEntry {
    mv: Move,
    score: i32,
    eval: i32,
    depth: i32,
    bound: u8,
}

/// Positions already searched: best move, score with its bound, depth and static evaluation.
/// Each slot is two atomics (key xor data, data), so threads share it without locks; a torn
/// write fails the key check and reads as a miss.
pub struct TranspositionTable {
    slots: Vec<[AtomicU64; 2]>,
    mask: usize,
    generation: AtomicU64,
}

impl TranspositionTable {
    pub const DEFAULT_MB: usize = 16;

    pub fn new(megabytes: usize) -> Self {
        let wanted = (megabytes.max(1) * 1024 * 1024 / 16).max(1024);
        let size = if wanted.is_power_of_two() {
            wanted
        } else {
            wanted.next_power_of_two() / 2
        };
        let mut slots = Vec::with_capacity(size);
        slots.resize_with(size, || [AtomicU64::new(0), AtomicU64::new(0)]);
        TranspositionTable {
            slots,
            mask: size - 1,
            generation: AtomicU64::new(0),
        }
    }

    pub fn megabytes(&self) -> usize {
        self.slots.len() * 16 / (1024 * 1024)
    }

    // data: move 18 bits | bound 2 | depth 8 (biased by 1) | score 18 (offset) | eval 18 (offset)
    fn pack(e: TtEntry) -> u64 {
        let clamp = |v: i32| (v.clamp(-131_000, 131_000) + 131_071) as u64 & 0x3_FFFF;
        (e.mv.0 as u64 & 0x3_FFFF)
            | (e.bound as u64) << 18
            | ((e.depth + 1).clamp(0, 255) as u64) << 20
            | clamp(e.score) << 28
            | clamp(e.eval) << 46
    }

    fn unpack(d: u64) -> TtEntry {
        let un = |v: u64| (v & 0x3_FFFF) as i32 - 131_071;
        TtEntry {
            mv: Move((d & 0x3_FFFF) as u32),
            bound: ((d >> 18) & 3) as u8,
            depth: ((d >> 20) & 0xFF) as i32 - 1,
            score: un(d >> 28),
            eval: un(d >> 46),
        }
    }

    #[inline(always)]
    fn probe(&self, key: u64) -> Option<TtEntry> {
        let slot = &self.slots[key as usize & self.mask];
        let data = slot[1].load(Ordering::Relaxed);
        let check = slot[0].load(Ordering::Relaxed);
        (data != 0 && check ^ data == key).then(|| Self::unpack(data))
    }

    #[inline(always)]
    fn store(&self, key: u64, e: TtEntry) {
        let slot = &self.slots[key as usize & self.mask];
        let old = slot[1].load(Ordering::Relaxed);
        if old != 0 && slot[0].load(Ordering::Relaxed) ^ old == key {
            let o = Self::unpack(old);
            // Keep a deeper result for the same position, unless the new one is exact.
            if o.depth > e.depth + 2 && e.bound != EXACT {
                return;
            }
        }
        let mut e = e;
        if e.mv == Move::NONE && old != 0 && slot[0].load(Ordering::Relaxed) ^ old == key {
            e.mv = Self::unpack(old).mv; // keep the known best move
        }
        let data = Self::pack(e);
        slot[0].store(key ^ data, Ordering::Relaxed);
        slot[1].store(data, Ordering::Relaxed);
    }

    /// Permille of a sample of slots in use, as UCI reports it.
    pub fn hashfull(&self) -> u32 {
        let n = self.slots.len().min(1000);
        (self.slots[..n]
            .iter()
            .filter(|s| s[1].load(Ordering::Relaxed) != 0)
            .count()
            * 1000
            / n) as u32
    }

    pub fn clear(&self) {
        for s in &self.slots {
            s[0].store(0, Ordering::Relaxed);
            s[1].store(0, Ordering::Relaxed);
        }
        self.generation.fetch_add(1, Ordering::Relaxed);
    }
}

#[inline(always)]
fn score_to_tt(score: i32, ply: usize) -> i32 {
    if score >= MATE_THRESHOLD {
        score + ply as i32
    } else if score <= -MATE_THRESHOLD {
        score - ply as i32
    } else {
        score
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

// MARK: Shared control

/// What all threads of one search share: stop flag, clocks and node counts.
pub struct SearchControl {
    pub stop: AtomicBool,
    /// Only ponder searches have a hit clock. It starts once, even if hit before worker setup.
    ponder_hit: Option<OnceLock<Instant>>,
    start: Instant,
    /// Milliseconds from start or ponder hit at which the search must stop; u64::MAX for none.
    hard_ms: AtomicU64,
    /// Milliseconds from start or ponder hit after which no new iteration starts; u64::MAX for none.
    soft_ms: AtomicU64,
    node_limit: u64,
    pub nodes: AtomicU64,
    pub tb_hits: AtomicU64,
}

impl SearchControl {
    pub fn new(limits: &Limits) -> Arc<SearchControl> {
        Self::with_ponder(limits, false)
    }

    pub fn with_ponder(limits: &Limits, ponder: bool) -> Arc<SearchControl> {
        let ms = limits
            .time
            .map(|t| t.as_millis() as u64)
            .unwrap_or(u64::MAX);
        Arc::new(SearchControl {
            stop: AtomicBool::new(false),
            ponder_hit: ponder.then(OnceLock::new),
            start: Instant::now(),
            hard_ms: AtomicU64::new(ms),
            soft_ms: AtomicU64::new(ms),
            node_limit: limits.nodes.unwrap_or(u64::MAX),
            nodes: AtomicU64::new(0),
            tb_hits: AtomicU64::new(0),
        })
    }

    /// Sets the time limits: `soft` ends iterative deepening, `hard` ends the search.
    pub fn set_times(&self, soft: Option<Duration>, hard: Option<Duration>) {
        let ms = |d: Option<Duration>| d.map(|d| d.as_millis() as u64).unwrap_or(u64::MAX);
        // A hit can precede this call. Never shift ponder budgets by worker setup time.
        let base = if self.ponder_hit.is_some() {
            0
        } else {
            self.elapsed_ms()
        };
        let shift = |v: u64| {
            if v == u64::MAX {
                v
            } else {
                v.saturating_add(base)
            }
        };
        self.soft_ms.store(shift(ms(soft)), Ordering::Relaxed);
        self.hard_ms.store(shift(ms(hard)), Ordering::Relaxed);
    }

    pub fn elapsed_ms(&self) -> u64 {
        self.start.elapsed().as_millis() as u64
    }

    pub fn elapsed(&self) -> Duration {
        self.start.elapsed()
    }

    pub fn is_pondering(&self) -> bool {
        self.ponder_hit
            .as_ref()
            .is_some_and(|hit| hit.get().is_none())
    }

    pub fn ponderhit(&self) {
        if let Some(hit) = &self.ponder_hit {
            hit.get_or_init(Instant::now);
        }
    }

    fn budget_ms(&self, now: Instant) -> Option<u64> {
        let start = match &self.ponder_hit {
            Some(hit) => *hit.get()?,
            None => self.start,
        };
        Some(now.saturating_duration_since(start).as_millis() as u64)
    }

    fn past_soft(&self, factor: f64, now: Instant) -> bool {
        let soft = self.soft_ms.load(Ordering::Relaxed);
        soft != u64::MAX
            && self
                .budget_ms(now)
                .is_some_and(|ms| ms as f64 >= soft as f64 * factor)
    }

    fn past_hard(&self, now: Instant) -> bool {
        let hard = self.hard_ms.load(Ordering::Relaxed);
        hard != u64::MAX && self.budget_ms(now).is_some_and(|ms| ms >= hard)
    }
}

// MARK: Reductions

fn lmr_table() -> &'static [[u8; 64]; 64] {
    static T: OnceLock<[[u8; 64]; 64]> = OnceLock::new();
    T.get_or_init(|| {
        let mut t = [[0u8; 64]; 64];
        for (d, row) in t.iter_mut().enumerate().skip(1) {
            for (n, r) in row.iter_mut().enumerate().skip(1) {
                *r = (0.75 + (d as f64).ln() * (n as f64).ln() / 2.25) as u8;
            }
        }
        t
    })
}

// MARK: Histories

const HISTORY_MAX: i32 = 16_384;
const CORRECTION_SIZE: usize = 16_384;

#[inline(always)]
fn gravity(entry: &mut i32, bonus: i32) {
    let b = bonus.clamp(-HISTORY_MAX, HISTORY_MAX);
    *entry += b - *entry * b.abs() / HISTORY_MAX;
}

#[inline(always)]
fn gravity16(entry: &mut i16, bonus: i32) {
    let mut v = i32::from(*entry);
    gravity(&mut v, bonus);
    *entry = v as i16;
}

fn history_bonus(depth: i32) -> i32 {
    (170 * depth - 80).min(1600)
}

/// Per-thread move-ordering memory.
struct Histories {
    /// [side][from][to]
    butterfly: Vec<i32>,
    /// [moved piece][to][captured kind]
    capture: Vec<i32>,
    /// [previous piece * 64 + previous to][piece * 64 + to]
    continuation: Vec<i16>,
    /// [previous piece][previous to]
    counter: Vec<Move>,
    /// [side][pawn key bucket]: average error of the static evaluation, scaled by 256
    correction: Vec<i32>,
}

impl Histories {
    fn new() -> Histories {
        Histories {
            butterfly: vec![0; 2 * 64 * 64],
            capture: vec![0; 12 * 64 * 6],
            continuation: vec![0; 768 * 768],
            counter: vec![Move::NONE; 12 * 64],
            correction: vec![0; 2 * CORRECTION_SIZE],
        }
    }
}

#[derive(Clone, Copy, Default)]
struct Frame {
    eval: i32,
    /// Piece * 64 + to of the move made from this ply, or usize::MAX for none / null.
    moved: usize,
    excluded: Move,
    killers: [Move; 2],
}

pub type InfoFn<'a> = dyn FnMut(&SearchInfo) + 'a;

/// One line of `info` output.
#[derive(Clone, Debug)]
pub struct SearchInfo {
    pub depth: u32,
    pub seldepth: u32,
    pub multipv: usize,
    pub score: i32,
    /// Some(true) for a lower bound (fail high), Some(false) for an upper bound.
    pub bound: Option<bool>,
    pub nodes: u64,
    pub time: Duration,
    pub hashfull: u32,
    pub tb_hits: u64,
    pub pv: Vec<Move>,
}

/// Root options that the UCI front end sets.
#[derive(Clone, Debug)]
pub struct RootOptions {
    pub multipv: usize,
    /// Only these moves are searched at the root (UCI `searchmoves`); empty for all.
    pub searchmoves: Vec<Move>,
    /// Stop as soon as a mate in this many moves is found (UCI `go mate`).
    pub mate: Option<u32>,
    /// This thread's index; helper threads (index > 0) skip some depths and do not report.
    pub thread: usize,
}

impl Default for RootOptions {
    fn default() -> Self {
        RootOptions {
            multipv: 1,
            searchmoves: Vec::new(),
            mate: None,
            thread: 0,
        }
    }
}

pub struct Searcher {
    tt: Arc<TranspositionTable>,
    pub control: Arc<SearchControl>,
    /// Nodes searched by this thread.
    pub nodes: u64,
    pub seldepth: usize,
    pub stopped: bool,
    /// Set from outside (UCI "stop") to end the search early. Kept for callers that predate
    /// `control`; either flag stops the search.
    pub stop: Arc<AtomicBool>,
    h: Histories,
    stack: Vec<Frame>,
    /// Probes Syzygy tablebases when set; returns WDL from the side to move: -2..=2.
    pub tb_probe: Option<fn(&Board) -> Option<i32>>,
    pub tb_max_pieces: u32,
    pub tb_probe_depth: i32,
    pending_nodes: u64,
    /// Called on the main thread for each root move after a few seconds (UCI `currmove`).
    pub currmove: Option<fn(Move, usize)>,
    is_main: bool,
}

const NO_MOVE_SLOT: usize = usize::MAX;

impl Searcher {
    pub fn new(limits: &Limits) -> Searcher {
        Searcher::with_table(
            Arc::new(TranspositionTable::new(TranspositionTable::DEFAULT_MB)),
            SearchControl::new(limits),
        )
    }

    pub fn with_table(tt: Arc<TranspositionTable>, control: Arc<SearchControl>) -> Searcher {
        Searcher {
            tt,
            control,
            nodes: 0,
            seldepth: 0,
            stopped: false,
            stop: Arc::new(AtomicBool::new(false)),
            h: Histories::new(),
            stack: vec![
                Frame {
                    moved: NO_MOVE_SLOT,
                    ..Frame::default()
                };
                MAX_PLY + 8
            ],
            tb_probe: None,
            tb_max_pieces: 0,
            tb_probe_depth: 1,
            pending_nodes: 0,
            currmove: None,
            is_main: true,
        }
    }

    /// Starts a new search on the same tables (histories are kept between moves).
    pub fn reset(&mut self, control: Arc<SearchControl>) {
        self.control = control;
        self.nodes = 0;
        self.seldepth = 0;
        self.stopped = false;
        for f in &mut self.stack {
            *f = Frame {
                moved: NO_MOVE_SLOT,
                ..Frame::default()
            };
        }
    }

    pub fn table(&self) -> &Arc<TranspositionTable> {
        &self.tt
    }

    #[inline(always)]
    fn out_of_time(&mut self) -> bool {
        if self.stopped {
            return true;
        }
        if self.nodes & 1023 == 0 {
            let c = &self.control;
            let total =
                c.nodes.fetch_add(self.pending_nodes, Ordering::Relaxed) + self.pending_nodes;
            self.pending_nodes = 0;
            if c.stop.load(Ordering::Relaxed)
                || self.stop.load(Ordering::Relaxed)
                || c.past_hard(Instant::now())
                || total >= c.node_limit
            {
                self.stopped = true;
                c.stop.store(true, Ordering::Relaxed);
            }
        }
        self.stopped
    }

    #[inline(always)]
    fn count_node(&mut self) {
        self.nodes += 1;
        self.pending_nodes += 1;
    }

    fn flush_nodes(&mut self) {
        self.control
            .nodes
            .fetch_add(self.pending_nodes, Ordering::Relaxed);
        self.pending_nodes = 0;
    }

    // MARK: Evaluation with correction

    fn corrected_eval(&self, b: &Board, raw: i32) -> i32 {
        let i = b.side * CORRECTION_SIZE + (b.pawn_key() as usize & (CORRECTION_SIZE - 1));
        (raw + self.h.correction[i] / 256).clamp(-TB_WIN + 1, TB_WIN - 1)
    }

    fn update_correction(&mut self, b: &Board, depth: i32, diff: i32) {
        let i = b.side * CORRECTION_SIZE + (b.pawn_key() as usize & (CORRECTION_SIZE - 1));
        let weight = (depth + 1).min(16);
        let e = &mut self.h.correction[i];
        *e = ((*e * (256 - weight) + diff * 256 * weight) / 256).clamp(-256 * 256, 256 * 256);
    }

    // MARK: Ordering

    fn piece_slot(b: &Board, m: Move) -> usize {
        b.mailbox[m.from()] as usize * 64 + m.to()
    }

    fn quiet_score(&self, b: &Board, m: Move, ply: usize) -> i32 {
        let slot = Self::piece_slot(b, m);
        let mut s = self.h.butterfly[b.side * 4096 + m.from() * 64 + m.to()];
        for back in [1usize, 2] {
            if ply >= back {
                let prev = self.stack[ply - back].moved;
                if prev != NO_MOVE_SLOT {
                    s += i32::from(self.h.continuation[prev * 768 + slot]);
                }
            }
        }
        s
    }

    fn capture_score(&self, b: &Board, m: Move) -> i32 {
        let victim = b.captured(m);
        let kind = if victim == NO_PIECE {
            PAWN
        } else {
            victim as usize % 6
        };
        VALUES[kind] * 16
            + self.h.capture[(b.mailbox[m.from()] as usize * 64 + m.to()) * 6 + kind] / 16
    }

    fn score_moves(
        &self,
        b: &Board,
        moves: &[Move],
        ply: usize,
        tt_move: Move,
        scores: &mut Vec<i32>,
    ) {
        scores.clear();
        let killers = self.stack[ply].killers;
        let counter = if ply > 0 && self.stack[ply - 1].moved != NO_MOVE_SLOT {
            self.h.counter[self.stack[ply - 1].moved]
        } else {
            Move::NONE
        };
        for &m in moves {
            let s = if m == tt_move {
                i32::MAX
            } else if b.captured(m) != NO_PIECE || m.promotion() == Some(QUEEN) {
                let base = if b.see_ge(m, -50) {
                    1_000_000_000
                } else {
                    -1_000_000_000
                };
                base + self.capture_score(b, m)
            } else if m.promotion().is_some() {
                -1_100_000_000
            } else if m == killers[0] {
                900_000_000
            } else if m == killers[1] {
                800_000_000
            } else if m == counter {
                700_000_000
            } else {
                let kind = b.mailbox[m.from()] as usize % 6;
                let mut q = self.quiet_score(b, m, ply)
                    + 16 * crate::eval::pst_gain(b.side, kind, m.from(), m.to());
                // Moving an attacked piece away first; a quiet move into a losing exchange last.
                if kind != PAWN && b.is_attacked(m.from(), 1 - b.side) {
                    q += 2_000;
                }
                if !b.see_ge(m, 0) {
                    q -= 500_000_000;
                }
                q
            };
            scores.push(s);
        }
    }

    #[inline(always)]
    fn pick(moves: &mut [Move], scores: &mut [i32], i: usize) -> Move {
        let mut best = i;
        for j in i + 1..moves.len() {
            if scores[j] > scores[best] {
                best = j;
            }
        }
        moves.swap(i, best);
        scores.swap(i, best);
        moves[i]
    }

    fn update_quiet_histories(
        &mut self,
        b: &Board,
        best: Move,
        quiets: &[Move],
        ply: usize,
        depth: i32,
    ) {
        let bonus = history_bonus(depth);
        let side = b.side;
        let k = &mut self.stack[ply].killers;
        if k[0] != best {
            k[1] = k[0];
            k[0] = best;
        }
        if ply > 0 && self.stack[ply - 1].moved != NO_MOVE_SLOT {
            self.h.counter[self.stack[ply - 1].moved] = best;
        }
        for &m in quiets {
            let delta = if m == best { bonus } else { -bonus };
            gravity(
                &mut self.h.butterfly[side * 4096 + m.from() * 64 + m.to()],
                delta,
            );
            let slot = Self::piece_slot(b, m);
            for back in [1usize, 2] {
                if ply >= back {
                    let prev = self.stack[ply - back].moved;
                    if prev != NO_MOVE_SLOT {
                        gravity16(&mut self.h.continuation[prev * 768 + slot], delta);
                    }
                }
            }
        }
    }

    fn update_capture_history(&mut self, b: &Board, m: Move, delta: i32) {
        let victim = b.captured(m);
        let kind = if victim == NO_PIECE {
            PAWN
        } else {
            victim as usize % 6
        };
        let i = (b.mailbox[m.from()] as usize * 64 + m.to()) * 6 + kind;
        gravity(&mut self.h.capture[i], delta);
    }

    // A mating move ends the game before the halfmove clock can trigger a draw.
    fn halfmove_score(b: &mut Board, in_check: bool, ply: usize) -> i32 {
        if in_check && !b.has_legal_move() {
            -(MATE - ply as i32)
        } else {
            0
        }
    }

    // MARK: Alpha-beta

    #[allow(clippy::too_many_arguments)]
    fn search(
        &mut self,
        b: &mut Board,
        depth: i32,
        mut alpha: i32,
        mut beta: i32,
        ply: usize,
        pv: &mut Vec<Move>,
        cut_node: bool,
    ) -> i32 {
        pv.clear();
        let pv_node = beta - alpha > 1;
        let root = ply == 0;
        let in_check = b.in_check();
        let depth = if in_check && ply < MAX_PLY / 2 {
            depth.max(0) + 1
        } else {
            depth
        };
        if depth <= 0 {
            return self.quiescence(b, alpha, beta, ply);
        }
        self.count_node();
        if self.out_of_time() {
            return 0;
        }
        self.seldepth = self.seldepth.max(ply);
        if ply >= MAX_PLY - 1 {
            return if in_check {
                0
            } else {
                self.corrected_eval(b, evaluate(b))
            };
        }

        if !root {
            if b.halfmove >= 100 {
                return Self::halfmove_score(b, in_check, ply);
            }
            if b.is_repetition() || b.has_insufficient_material() {
                return 0;
            }
            // Mate distance pruning.
            alpha = alpha.max(-(MATE - ply as i32));
            beta = beta.min(MATE - ply as i32 - 1);
            if alpha >= beta {
                return alpha;
            }
        }

        let excluded = self.stack[ply].excluded;
        let key = b.hash;
        let tt = if excluded == Move::NONE {
            self.tt.probe(key)
        } else {
            None
        };
        let tt_move = tt
            .map(|e| e.mv)
            .filter(|&m| m != Move::NONE)
            .unwrap_or(Move::NONE);
        let tt_score = tt.map(|e| score_from_tt(e.score, ply));
        if let (Some(e), Some(s)) = (tt, tt_score) {
            if !pv_node && e.depth >= depth && b.halfmove < 90 {
                let cut = match e.bound {
                    EXACT => true,
                    LOWER => s >= beta,
                    UPPER => s <= alpha,
                    _ => false,
                };
                if cut {
                    return s;
                }
            }
        }

        // Tablebases: an exact result for few pieces, below the root.
        if let Some(probe) = self.tb_probe {
            let pieces = b.occupied().count_ones();
            if !root
                && excluded == Move::NONE
                && b.halfmove == 0
                && b.castling == 0
                && pieces <= self.tb_max_pieces
                && (pieces < self.tb_max_pieces || depth >= self.tb_probe_depth)
            {
                if let Some(wdl) = probe(b) {
                    self.control.tb_hits.fetch_add(1, Ordering::Relaxed);
                    let (score, bound) = match wdl {
                        2 => (TB_WIN - ply as i32, LOWER),
                        -2 => (-TB_WIN + ply as i32, UPPER),
                        _ => (wdl, EXACT), // cursed wins and blessed losses are draws by the 50-move rule
                    };
                    if bound == EXACT
                        || (bound == LOWER && score >= beta)
                        || (bound == UPPER && score <= alpha)
                    {
                        self.tt.store(
                            key,
                            TtEntry {
                                mv: Move::NONE,
                                score: score_to_tt(score, ply),
                                eval: 0,
                                depth: (depth + 6).min(MAX_PLY as i32),
                                bound,
                            },
                        );
                        return score;
                    }
                }
            }
        }

        // Static evaluation.
        let raw_eval;
        let eval;
        if in_check {
            raw_eval = -INFINITY;
            eval = -INFINITY;
            self.stack[ply].eval = -INFINITY;
        } else {
            raw_eval = match tt {
                Some(e) if e.bound != NONE_BOUND => e.eval,
                _ => evaluate(b),
            };
            let corrected = self.corrected_eval(b, raw_eval);
            self.stack[ply].eval = corrected;
            // A TT score is a better estimate when its bound points the right way.
            eval = match (tt, tt_score) {
                (Some(e), Some(s))
                    if s.abs() < TB_WIN
                        && (e.bound == EXACT
                            || (e.bound == LOWER && s > corrected)
                            || (e.bound == UPPER && s < corrected)) =>
                {
                    s
                }
                _ => corrected,
            };
            if tt.is_none() && excluded == Move::NONE {
                self.tt.store(
                    key,
                    TtEntry {
                        mv: Move::NONE,
                        score: 0,
                        eval: raw_eval,
                        depth: -1,
                        bound: NONE_BOUND,
                    },
                );
            }
        }
        let improving = !in_check
            && ply >= 2
            && self.stack[ply - 2].eval != -INFINITY
            && self.stack[ply].eval > self.stack[ply - 2].eval;
        self.stack[ply + 1].killers = [Move::NONE; 2];
        self.stack[ply + 2].excluded = Move::NONE;

        let side = b.side;
        if !pv_node && !in_check && excluded == Move::NONE {
            // Razoring: far below alpha, check whether captures can recover.
            if depth <= 3 && eval + 450 + 250 * depth * depth < alpha {
                let q = self.quiescence(b, alpha - 1, alpha, ply);
                if q < alpha && q.abs() < TB_WIN {
                    return q;
                }
            }
            // Reverse futility: far above beta, assume a quiet move holds it.
            if depth <= 8
                && eval < TB_WIN
                && eval - (75 * (depth - i32::from(improving))).max(0) >= beta
            {
                return (eval + beta) / 2;
            }
            // Null move: if passing still fails high, a real move will too.
            let last_null = b.last_move() == Some(Move::NONE);
            if cut_node
                && depth >= 3
                && eval >= beta
                && !last_null
                && b.has_non_pawn_material(side)
                && beta > -TB_WIN
            {
                let r = 3 + depth / 4 + ((eval - beta) / 200).min(3);
                self.stack[ply].moved = NO_MOVE_SLOT;
                b.make_null();
                let mut child = Vec::new();
                let score =
                    -self.search(b, depth - r, -beta, -beta + 1, ply + 1, &mut child, false);
                b.unmake_null();
                if self.stopped {
                    return 0;
                }
                if score >= beta {
                    return if score >= TB_WIN { beta } else { score };
                }
            }
            // ProbCut: a capture that beats beta by a margin at reduced depth cuts here too.
            let pc_beta = beta + 200 - 50 * i32::from(improving);
            if depth >= 5
                && beta.abs() < TB_WIN
                && !tt_score.is_some_and(|s| tt.unwrap().depth >= depth - 3 && s < pc_beta)
            {
                let mut list = MoveList::new();
                b.generate(&mut list, true);
                let mut child = Vec::new();
                for &m in list.as_slice() {
                    if m == excluded || !b.see_ge(m, pc_beta - eval) {
                        continue;
                    }
                    self.stack[ply].moved = Self::piece_slot(b, m);
                    b.make(m);
                    if b.left_king_in_check() {
                        b.unmake();
                        continue;
                    }
                    let mut score = -self.quiescence(b, -pc_beta, -pc_beta + 1, ply + 1);
                    if score >= pc_beta {
                        score = -self.search(
                            b,
                            depth - 4,
                            -pc_beta,
                            -pc_beta + 1,
                            ply + 1,
                            &mut child,
                            !cut_node,
                        );
                    }
                    b.unmake();
                    if self.stopped {
                        return 0;
                    }
                    if score >= pc_beta {
                        self.tt.store(
                            key,
                            TtEntry {
                                mv: m,
                                score: score_to_tt(score, ply),
                                eval: raw_eval,
                                depth: depth - 3,
                                bound: LOWER,
                            },
                        );
                        return score;
                    }
                }
            }
        }

        // Internal iterative reduction: without a TT move, this node is probably less important.
        let mut depth = depth;
        if depth >= 4 && tt_move == Move::NONE && excluded == Move::NONE && (pv_node || cut_node) {
            depth -= 1;
        }

        let mut list = MoveList::new();
        b.generate(&mut list, false);
        let moves = list.as_mut_slice();
        let mut scores = Vec::with_capacity(moves.len());
        self.score_moves(b, moves, ply, tt_move, &mut scores);

        let alpha_start = alpha;
        let mut best = -INFINITY;
        let mut best_move = Move::NONE;
        let mut legal = 0;
        let mut child_pv = Vec::with_capacity(32);
        let mut quiets_tried: Vec<Move> = Vec::with_capacity(32);
        let mut captures_tried: Vec<Move> = Vec::with_capacity(16);
        let mut skip_quiets = false;
        let lmr = lmr_table();

        for i in 0..moves.len() {
            let m = Self::pick(moves, &mut scores, i);
            if m == excluded {
                continue;
            }
            let is_capture = b.captured(m) != NO_PIECE;
            let is_quiet = !is_capture && m.promotion().is_none();
            let quiet_check = is_quiet && !root && b.gives_check(m);
            if is_quiet && skip_quiets && !quiet_check {
                continue;
            }
            let history = if is_quiet {
                self.quiet_score(b, m, ply)
            } else {
                0
            };

            // Pruning of late moves, once a move that does not lose has been found.
            if !root && best > -TB_WIN && b.has_non_pawn_material(side) {
                let lmr_depth =
                    (depth - 1 - i32::from(lmr[depth.min(63) as usize][(legal + 1).min(63)]))
                        .max(0);
                if is_quiet && !quiet_check {
                    // Late-move pruning.
                    if legal >= ((4 + 2 * depth * depth) / (2 - i32::from(improving))) as usize {
                        skip_quiets = true;
                        continue;
                    }
                    // Futility: even a big positional gain would not reach alpha.
                    if !in_check
                        && alpha.abs() < TB_WIN
                        && lmr_depth <= 8
                        && eval + 90 + 110 * lmr_depth + history / 64 <= alpha
                    {
                        continue;
                    }
                    // History pruning.
                    if lmr_depth <= 3 && history < -2_000 * depth {
                        continue;
                    }
                    if !b.see_ge(m, -25 * lmr_depth * lmr_depth) {
                        continue;
                    }
                } else if !is_quiet && depth <= 8 && !b.see_ge(m, -90 * depth) {
                    continue;
                }
            }

            // Singular extension: if every other move fails well below the TT score, the TT
            // move is the only good one and gets searched deeper.
            let mut extension = 0;
            if !root && m == tt_move && depth >= 7 && excluded == Move::NONE && ply < MAX_PLY / 2 {
                if let (Some(e), Some(s)) = (tt, tt_score) {
                    if e.depth >= depth - 3 && e.bound & LOWER != 0 && s.abs() < TB_WIN {
                        let s_beta = s - 2 * depth;
                        self.stack[ply].excluded = m;
                        let mut tmp = Vec::new();
                        let value = self.search(
                            b,
                            (depth - 1) / 2,
                            s_beta - 1,
                            s_beta,
                            ply,
                            &mut tmp,
                            cut_node,
                        );
                        self.stack[ply].excluded = Move::NONE;
                        if self.stopped {
                            return 0;
                        }
                        if value < s_beta {
                            extension = if !pv_node && value < s_beta - 20 {
                                2
                            } else {
                                1
                            };
                        } else if s_beta >= beta {
                            return s_beta; // multi-cut: several moves beat beta
                        } else if s >= beta {
                            extension = -1;
                        }
                    }
                }
            }

            self.stack[ply].moved = Self::piece_slot(b, m);
            b.make(m);
            if b.left_king_in_check() {
                b.unmake();
                continue;
            }
            legal += 1;
            let gives_check = b.in_check();
            let new_depth = depth - 1 + extension;

            let mut score;
            if legal == 1 {
                score = -self.search(
                    b,
                    new_depth,
                    -beta,
                    -alpha,
                    ply + 1,
                    &mut child_pv,
                    !pv_node && !cut_node,
                );
            } else {
                // Late-move reductions.
                let mut r = 0;
                if depth >= 3
                    && legal > 1 + usize::from(pv_node)
                    && (is_quiet || !b_see_good(scores[i]))
                {
                    r = i32::from(lmr[depth.min(63) as usize][legal.min(63)]);
                    r += i32::from(!pv_node);
                    r += i32::from(cut_node);
                    r -= i32::from(improving);
                    r -= i32::from(gives_check);
                    r -= i32::from(
                        m == self.stack[ply].killers[0] || m == self.stack[ply].killers[1],
                    );
                    if is_quiet {
                        r -= history / 8_000;
                    }
                    r = r.clamp(0, new_depth - 1);
                }
                score = -self.search(
                    b,
                    new_depth - r,
                    -alpha - 1,
                    -alpha,
                    ply + 1,
                    &mut child_pv,
                    true,
                );
                if score > alpha && r > 0 {
                    score = -self.search(
                        b,
                        new_depth,
                        -alpha - 1,
                        -alpha,
                        ply + 1,
                        &mut child_pv,
                        !cut_node,
                    );
                }
                if pv_node && score > alpha && score < beta {
                    score =
                        -self.search(b, new_depth, -beta, -alpha, ply + 1, &mut child_pv, false);
                }
            }
            b.unmake();
            if self.stopped {
                return 0;
            }

            if score > best {
                best = score;
                if score > alpha {
                    best_move = m;
                    pv.clear();
                    pv.push(m);
                    pv.extend_from_slice(&child_pv);
                    if score >= beta {
                        break;
                    }
                    alpha = score;
                }
            }
            if m != best_move {
                if is_quiet {
                    quiets_tried.push(m);
                } else if is_capture {
                    captures_tried.push(m);
                }
            }
        }

        if legal == 0 {
            if excluded != Move::NONE {
                return alpha;
            }
            return if in_check { -(MATE - ply as i32) } else { 0 };
        }

        if best >= beta && best_move != Move::NONE {
            let bonus = history_bonus(depth);
            if b.captured(best_move) == NO_PIECE && best_move.promotion().is_none() {
                quiets_tried.push(best_move);
                self.update_quiet_histories(b, best_move, &quiets_tried, ply, depth);
            } else {
                self.update_capture_history(b, best_move, bonus);
            }
            for &c in &captures_tried {
                self.update_capture_history(b, c, -bonus);
            }
        }

        if excluded == Move::NONE {
            let bound = if best >= beta {
                LOWER
            } else if pv_node && best > alpha_start {
                EXACT
            } else {
                UPPER
            };
            self.tt.store(
                key,
                TtEntry {
                    mv: best_move,
                    score: score_to_tt(best, ply),
                    eval: raw_eval,
                    depth,
                    bound,
                },
            );
            // Learn how far the static evaluation was off in quiet positions.
            let best_quiet = best_move == Move::NONE
                || (b.captured(best_move) == NO_PIECE && best_move.promotion().is_none());
            if !in_check && best_quiet && best.abs() < TB_WIN {
                let static_eval = self.stack[ply].eval;
                let fits = !(bound == LOWER && best <= static_eval)
                    && !(bound == UPPER && best >= static_eval);
                if fits {
                    self.update_correction(b, depth, best - static_eval);
                }
            }
        }
        best
    }

    fn quiescence(&mut self, b: &mut Board, mut alpha: i32, beta: i32, ply: usize) -> i32 {
        self.count_node();
        if self.out_of_time() {
            return 0;
        }
        self.seldepth = self.seldepth.max(ply);
        let in_check = b.in_check();
        // A quiet escape suffices. Outside check, vacating the king square
        // cannot uncover a slider attack on a neighboring destination.
        if !in_check {
            let mut steps =
                crate::attacks::KING_ATTACKS[b.king_square(b.side)] & !b.by_color[b.side];
            while steps != 0 && b.is_attacked(steps.trailing_zeros() as usize, 1 - b.side) {
                steps &= steps - 1;
            }
            if steps == 0 && !b.has_legal_move() {
                return 0;
            }
        }
        // Avoid scanning all squares in ordinary middlegames.
        if (0..2).all(|c| {
            [PAWN, ROOK, QUEEN]
                .iter()
                .all(|&p| b.pieces[6 * c + p] == 0)
        }) && b.has_insufficient_material()
        {
            return 0;
        }
        if ply >= MAX_PLY - 1 {
            if in_check && !b.has_legal_move() {
                return ply as i32 - MATE;
            }
            return self.corrected_eval(b, evaluate(b));
        }
        if b.halfmove >= 100 {
            return Self::halfmove_score(b, in_check, ply);
        }
        if b.is_repetition() {
            return 0;
        }
        let pv_node = beta - alpha > 1;
        let key = b.hash;
        let tt = self.tt.probe(key);
        if let Some(e) = tt {
            let s = score_from_tt(e.score, ply);
            if !pv_node && e.bound != NONE_BOUND {
                let cut = match e.bound {
                    EXACT => true,
                    LOWER => s >= beta,
                    _ => s <= alpha,
                };
                if cut {
                    return s;
                }
            }
        }
        let mut list = MoveList::new();

        if in_check {
            b.generate(&mut list, false);
            let moves = list.as_mut_slice();
            let mut scores = Vec::with_capacity(moves.len());
            self.score_moves(
                b,
                moves,
                ply.min(MAX_PLY - 1),
                tt.map(|e| e.mv).unwrap_or(Move::NONE),
                &mut scores,
            );
            let mut legal = 0;
            let mut best = -INFINITY;
            for i in 0..moves.len() {
                let m = Self::pick(moves, &mut scores, i);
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
            return if legal == 0 {
                -(MATE - ply as i32)
            } else {
                best
            };
        }

        let raw = match tt {
            Some(e) if e.bound != NONE_BOUND || e.depth == -1 => e.eval,
            _ => evaluate(b),
        };
        let stand_pat = self.corrected_eval(b, raw);
        if stand_pat >= beta {
            return stand_pat;
        }
        alpha = alpha.max(stand_pat);

        b.generate(&mut list, true);
        let moves = list.as_mut_slice();
        let mut scores = Vec::with_capacity(moves.len());
        self.score_moves(
            b,
            moves,
            ply.min(MAX_PLY - 1),
            tt.map(|e| e.mv).unwrap_or(Move::NONE),
            &mut scores,
        );
        let mut best = stand_pat;
        for i in 0..moves.len() {
            let m = Self::pick(moves, &mut scores, i);
            let victim = b.captured(m);
            let gain = if victim != NO_PIECE {
                VALUES[victim as usize % 6]
            } else {
                0
            } + if m.promotion() == Some(QUEEN) { 800 } else { 0 };
            if stand_pat + gain + 200 < alpha {
                continue; // delta pruning: cannot raise alpha
            }
            if !b.see_ge(m, 0) {
                continue; // losing capture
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
            if score > best {
                best = score;
                if score >= beta {
                    return score;
                }
                alpha = alpha.max(score);
            }
        }
        best
    }

    // MARK: Root

    /// Iterative deepening. `report` is called after each completed iteration with the best line.
    pub fn best_line(
        &mut self,
        b: &mut Board,
        max_depth: u32,
        mut report: impl FnMut(&SearchLine),
    ) -> Option<SearchLine> {
        let lines = self.search_root(
            b,
            max_depth,
            &RootOptions::default(),
            &mut |info: &SearchInfo| {
                if info.multipv == 1 && info.bound.is_none() {
                    report(&SearchLine {
                        mv: info.pv[0],
                        score: info.score,
                        pv: info.pv.clone(),
                        depth: info.depth,
                        nodes: info.nodes,
                    });
                }
            },
        );
        lines.into_iter().next()
    }

    /// Iterative deepening with aspiration windows, MultiPV and searchmoves. Returns the
    /// lines of the last completed (or usefully partial) iteration, best first.
    pub fn search_root(
        &mut self,
        b: &mut Board,
        max_depth: u32,
        opts: &RootOptions,
        info: &mut InfoFn,
    ) -> Vec<SearchLine> {
        let mut root: Vec<Move> = b.legal_moves();
        if !opts.searchmoves.is_empty() {
            root.retain(|m| opts.searchmoves.contains(m));
        }
        if root.is_empty() {
            return Vec::new();
        }
        let multipv = opts.multipv.clamp(1, root.len());
        self.is_main = opts.thread == 0;
        // (move, score, pv) of the previous iteration, in order.
        let mut lines: Vec<SearchLine> = Vec::new();
        let mut prev_best = Move::NONE;
        let mut stability = 0u32;
        let mut prev_score = 0;
        for depth in 1..=max_depth.max(1) {
            // Helper threads spread over depths so they do not repeat the main thread's work.
            if opts.thread > 0 && depth > 2 && (depth as usize + opts.thread).is_multiple_of(3) {
                continue;
            }
            self.seldepth = 0;
            let mut results: Vec<(Move, i32, Vec<Move>)> = Vec::with_capacity(root.len());
            let complete = if multipv == 1 {
                self.root_aspiration(
                    b,
                    depth,
                    &mut root,
                    lines.first().map(|l| l.score),
                    &mut results,
                    opts,
                    info,
                )
            } else {
                self.root_multipv(b, depth, &root, multipv, &mut results)
            };
            if !complete {
                // A partly searched iteration still counts if its best move beat the previous best.
                if let (Some((m, s, pv)), Some(prev)) = (results.first().cloned(), lines.first()) {
                    if m != prev.mv && s > prev.score && multipv == 1 {
                        lines[0] = SearchLine {
                            mv: m,
                            score: s,
                            pv,
                            depth,
                            nodes: self.nodes,
                        };
                    }
                }
                break;
            }
            results.sort_by_key(|r| -r.1);
            let order: Vec<Move> = results.iter().map(|r| r.0).collect();
            root.retain(|m| !order.contains(m));
            let mut next = order;
            next.append(&mut root);
            root = next;
            lines = results
                .iter()
                .take(multipv)
                .map(|(m, s, pv)| SearchLine {
                    mv: *m,
                    score: *s,
                    pv: pv.clone(),
                    depth,
                    nodes: self.nodes,
                })
                .collect();
            self.flush_nodes();
            if opts.thread == 0 {
                for (k, l) in lines.iter().enumerate() {
                    info(&SearchInfo {
                        depth,
                        seldepth: self.seldepth as u32,
                        multipv: k + 1,
                        score: l.score,
                        bound: None,
                        nodes: self.control.nodes.load(Ordering::Relaxed),
                        time: self.control.elapsed(),
                        hashfull: self.tt.hashfull(),
                        tb_hits: self.control.tb_hits.load(Ordering::Relaxed),
                        pv: l.pv.clone(),
                    });
                }
            }
            let best = &lines[0];
            if let (Some(n), Some(m)) = (opts.mate, best.mate_in()) {
                if m > 0 && m as u32 <= n {
                    break;
                }
            }
            if best.score.abs() >= MATE_THRESHOLD
                && multipv == 1
                && opts.mate.is_none()
                && depth as i32 > 2 * (MATE - best.score.abs())
            {
                break; // a forced mate, searched deep enough to be sure it is the shortest
            }
            // Time: stop early when the best move is stable, later when it changes or the score drops.
            if opts.thread == 0 {
                stability = if best.mv == prev_best {
                    (stability + 1).min(6)
                } else {
                    0
                };
                let drop = (prev_score - best.score).clamp(0, 100) as f64 / 100.0;
                let factor = (1.3 - 0.1 * stability as f64 + 0.5 * drop).clamp(0.45, 1.8);
                prev_best = best.mv;
                prev_score = best.score;
                if self.control.past_soft(factor, Instant::now()) {
                    break;
                }
            }
            if self.control.stop.load(Ordering::Relaxed) {
                break;
            }
        }
        self.flush_nodes();
        if opts.thread == 0 {
            self.control.stop.store(true, Ordering::Relaxed);
        }
        lines
    }

    /// One iteration with an aspiration window around the previous score. `results` is filled
    /// with root moves that beat alpha. Returns whether the iteration finished.
    #[allow(clippy::too_many_arguments)]
    fn root_aspiration(
        &mut self,
        b: &mut Board,
        depth: u32,
        root: &mut [Move],
        prev: Option<i32>,
        results: &mut Vec<(Move, i32, Vec<Move>)>,
        opts: &RootOptions,
        info: &mut InfoFn,
    ) -> bool {
        let mut delta = 20;
        let (mut alpha, mut beta) = match prev {
            Some(s) if depth >= 4 && s.abs() < TB_WIN => (s - delta, s + delta),
            _ => (-INFINITY, INFINITY),
        };
        loop {
            results.clear();
            let (score, complete) = self.root_window(b, depth, root, alpha, beta, results);
            if !complete {
                return false;
            }
            if score <= alpha && alpha > -INFINITY {
                if opts.thread == 0 && self.control.elapsed() > Duration::from_secs(3) {
                    self.report_bound(depth, alpha, false, results, info);
                }
                beta = (alpha + beta) / 2;
                alpha = (score - delta).max(-INFINITY);
            } else if score >= beta && beta < INFINITY {
                if opts.thread == 0 && self.control.elapsed() > Duration::from_secs(3) {
                    self.report_bound(depth, beta, true, results, info);
                }
                beta = (score + delta).min(INFINITY);
            } else {
                return true;
            }
            delta += delta;
            if delta > 1_000 {
                alpha = -INFINITY;
                beta = INFINITY;
            }
        }
    }

    fn report_bound(
        &self,
        depth: u32,
        score: i32,
        lower: bool,
        results: &[(Move, i32, Vec<Move>)],
        info: &mut InfoFn,
    ) {
        if let Some((_, _, pv)) = results.iter().max_by_key(|r| r.1) {
            info(&SearchInfo {
                depth,
                seldepth: self.seldepth as u32,
                multipv: 1,
                score,
                bound: Some(lower),
                nodes: self.control.nodes.load(Ordering::Relaxed),
                time: self.control.elapsed(),
                hashfull: self.tt.hashfull(),
                tb_hits: self.control.tb_hits.load(Ordering::Relaxed),
                pv: pv.clone(),
            });
        }
    }

    /// Searches the root moves in order inside (alpha, beta) with PVS. Returns the best score
    /// and whether every move was searched.
    fn root_window(
        &mut self,
        b: &mut Board,
        depth: u32,
        root: &[Move],
        mut alpha: i32,
        beta: i32,
        results: &mut Vec<(Move, i32, Vec<Move>)>,
    ) -> (i32, bool) {
        let mut best = -INFINITY;
        let mut child = Vec::with_capacity(64);
        for (i, &m) in root.iter().enumerate() {
            if let Some(report) = self.currmove {
                if self.is_main && self.control.elapsed() > Duration::from_secs(3) {
                    report(m, i + 1);
                }
            }
            self.stack[0].moved = Self::piece_slot(b, m);
            self.count_node();
            b.make(m);
            let d = depth as i32 - 1;
            let mut score;
            if i == 0 {
                score = -self.search(b, d, -beta, -alpha, 1, &mut child, false);
            } else {
                score = -self.search(b, d, -alpha - 1, -alpha, 1, &mut child, true);
                if score > alpha && score < beta && !self.stopped {
                    score = -self.search(b, d, -beta, -alpha, 1, &mut child, false);
                }
            }
            b.unmake();
            if self.stopped {
                return (best, false);
            }
            let mut pv = vec![m];
            pv.extend_from_slice(&child);
            results.push((
                m,
                if score > alpha || i == 0 {
                    score
                } else {
                    alpha.min(score)
                },
                pv,
            ));
            if score > best {
                best = score;
                if score > alpha {
                    alpha = score;
                    if score >= beta {
                        // Keep the move first next time.
                        let last = results.len() - 1;
                        results.swap(0, last);
                        return (score, true);
                    }
                }
            }
        }
        (best, true)
    }

    /// One iteration reporting the `k` best root moves with exact scores.
    fn root_multipv(
        &mut self,
        b: &mut Board,
        depth: u32,
        root: &[Move],
        k: usize,
        results: &mut Vec<(Move, i32, Vec<Move>)>,
    ) -> bool {
        let mut child = Vec::with_capacity(64);
        for &m in root {
            // The k-th best score so far: a move must beat it to be among the lines.
            let mut sorted: Vec<i32> = results.iter().map(|r| r.1).collect();
            sorted.sort_by_key(|s| -s);
            let alpha = if sorted.len() >= k {
                sorted[k - 1]
            } else {
                -INFINITY
            };
            self.stack[0].moved = Self::piece_slot(b, m);
            b.make(m);
            let d = depth as i32 - 1;
            let mut score = if alpha > -INFINITY {
                -self.search(b, d, -alpha - 1, -alpha, 1, &mut child, true)
            } else {
                -self.search(b, d, -INFINITY, INFINITY, 1, &mut child, false)
            };
            if alpha > -INFINITY && score > alpha && !self.stopped {
                score = -self.search(b, d, -INFINITY, -alpha, 1, &mut child, false);
            }
            b.unmake();
            if self.stopped {
                results.sort_by_key(|r| -r.1);
                return false;
            }
            let mut pv = vec![m];
            pv.extend_from_slice(&child);
            results.push((m, score, pv));
        }
        true
    }

    /// Exact score of one root move at a given depth, from the root side's point of view.
    pub fn score_of(&mut self, b: &mut Board, m: Move, depth: u32) -> (i32, Vec<Move>) {
        let mut child_pv = Vec::new();
        self.stack[0].moved = Self::piece_slot(b, m);
        b.make(m);
        let score = -self.search(
            b,
            depth as i32 - 1,
            -INFINITY,
            INFINITY,
            1,
            &mut child_pv,
            false,
        );
        b.unmake();
        let mut pv = vec![m];
        pv.extend(child_pv);
        (score, pv)
    }

    /// Permille of the transposition table in use.
    pub fn hashfull(&self) -> u32 {
        self.tt.hashfull()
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
        self.count_node();
        if self.out_of_time() {
            return None;
        }
        let mut list = MoveList::new();
        b.generate(&mut list, false);
        let moves = list.as_mut_slice();
        let mut scores = Vec::with_capacity(moves.len());
        self.score_moves(b, moves, 0, Move::NONE, &mut scores);
        for i in 0..moves.len() {
            let m = Self::pick(moves, &mut scores, i);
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

/// Whether an ordering score marks a capture that does not lose material.
#[inline(always)]
fn b_see_good(score: i32) -> bool {
    score >= 1_000_000_000 - 100_000
}

// MARK: Threads

/// Searches with `threads` threads sharing one transposition table (lazy SMP). Thread 0
/// reports and decides; the others fill the table. Returns thread 0's lines.
// The public lazy-SMP entry point keeps its flat, caller-oriented arguments.
#[allow(clippy::too_many_arguments)]
pub fn search_threads(
    b: &Board,
    tt: &Arc<TranspositionTable>,
    control: &Arc<SearchControl>,
    threads: usize,
    max_depth: u32,
    opts: &RootOptions,
    configure: &(dyn Fn(&mut Searcher) + Sync),
    info: &mut InfoFn,
) -> Vec<SearchLine> {
    let threads = threads.max(1);
    std::thread::scope(|scope| {
        for t in 1..threads {
            let mut board = b.clone();
            let tt = tt.clone();
            let control = control.clone();
            let mut o = opts.clone();
            o.thread = t;
            o.multipv = 1;
            std::thread::Builder::new()
                .stack_size(16 << 20)
                .spawn_scoped(scope, move || {
                    let mut s = Searcher::with_table(tt, control);
                    configure(&mut s);
                    s.search_root(&mut board, max_depth, &o, &mut |_: &SearchInfo| {});
                })
                .expect("search thread");
        }
        let mut board = b.clone();
        let mut s = Searcher::with_table(tt.clone(), control.clone());
        configure(&mut s);
        let lines = s.search_root(&mut board, max_depth, opts, info);
        control.stop.store(true, Ordering::Relaxed);
        lines
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::game::{Game, GameResult};

    #[test]
    fn horizon_stalemate_precedes_stand_pat() {
        for (fen, mv) in [
            ("k7/8/2K5/8/1Q6/8/8/8 w - - 0 1", "b4b6"),
            ("8/8/8/1q6/8/2k5/8/K7 b - - 0 1", "b5b3"),
        ] {
            let mut b = Board::from_fen(fen).unwrap();
            let m = b.parse_uci(mv).unwrap();
            let mut s = Searcher::new(&Limits::depth(2));
            assert_eq!(s.score_of(&mut b, m, 1).0, 0);
            b.make(m);
            assert_eq!(
                Game::new(&b.to_fen()).unwrap().result(),
                Some(GameResult::Stalemate)
            );
            for (alpha, beta) in [(-INFINITY, INFINITY), (-2001, -2000), (-1, 0), (0, 1)] {
                assert_eq!(s.quiescence(&mut b, alpha, beta, 1), 0);
            }
            // A cached bound must not bypass terminal detection in a null window.
            s.tt.store(
                b.hash,
                TtEntry {
                    mv: Move::NONE,
                    score: -984,
                    eval: -984,
                    depth: 1,
                    bound: UPPER,
                },
            );
            assert_eq!(s.quiescence(&mut b, -1, 0, 1), 0);
            b.unmake();
            assert_eq!(s.score_of(&mut b, m, 2).0, 0);
            assert_eq!(s.score_of(&mut b, m, 1).0, 0);
            assert_eq!(b.to_fen(), fen);
        }
    }

    #[test]
    fn horizon_distinguishes_escape_mate_and_dead_material() {
        let mut s = Searcher::new(&Limits::depth(1));
        let mut escape = Board::from_fen("k7/8/2K5/1Q6/8/8/8/8 b - - 0 1").unwrap();
        assert_eq!(escape.legal_moves().len(), 1);
        assert!(s.quiescence(&mut escape, -INFINITY, INFINITY, 1) < 0);
        let mut mate = Board::from_fen("k7/1Q6/2K5/8/8/8/8/8 b - - 0 1").unwrap();
        assert_eq!(s.quiescence(&mut mate, -INFINITY, INFINITY, 1), 1 - MATE);
        let mut dead = Board::from_fen("k7/8/2K5/1N6/8/8/8/8 b - - 0 1").unwrap();
        assert_eq!(s.quiescence(&mut dead, -INFINITY, INFINITY, 1), 0);
    }

    #[test]
    fn mate_precedes_halfmove_draw_in_both_searches() {
        let mut searcher = Searcher::new(&Limits::depth(2));
        for (position, mv) in [
            ("7k/8/5KQ1/8/8/8/8/8 w", "g6g7"),
            ("8/8/8/8/8/5kq1/8/7K b", "g3g2"),
        ] {
            for clock in [98, 99, 148, 149] {
                let mut b = Board::from_fen(&format!("{position} - - {clock} 76")).unwrap();
                let winner = b.side;
                let m = b.parse_uci(mv).unwrap();
                b.make(m);
                assert_eq!(b.halfmove, clock + 1);
                assert_eq!(
                    Game::new(&b.to_fen()).unwrap().result(),
                    Some(GameResult::Checkmate { winner })
                );
                assert_eq!(
                    searcher.search(&mut b, 1, -INFINITY, INFINITY, 1, &mut Vec::new(), false),
                    1 - MATE
                );
                assert_eq!(
                    searcher.quiescence(&mut b, -INFINITY, INFINITY, 1),
                    1 - MATE
                );
            }
        }
    }

    #[test]
    fn halfmove_draw_with_legal_moves_even_in_check() {
        let mut searcher = Searcher::new(&Limits::depth(2));
        for (position, checked) in [
            ("7k/8/4K3/8/8/8/8/Q7 b", true),
            ("q7/8/8/8/8/4k3/8/7K w", true),
            ("7k/8/5K2/8/8/8/8/1Q6 b", false),
            ("1q6/8/8/8/8/5k2/8/7K w", false),
        ] {
            for (clock, fullmove) in [(100, 76), (150, 76), (u16::MAX, 76), (100, u16::MAX)] {
                let mut b = Board::from_fen(&format!("{position} - - {clock} {fullmove}")).unwrap();
                assert_eq!(b.in_check(), checked);
                assert!(b.has_legal_move());
                assert_eq!(
                    searcher.search(&mut b, 1, -INFINITY, INFINITY, 1, &mut Vec::new(), false),
                    0
                );
                assert_eq!(searcher.quiescence(&mut b, -INFINITY, INFINITY, 1), 0);
                assert_eq!((b.halfmove, b.fullmove), (clock, fullmove));
            }
        }
    }
}

#[cfg(test)]
mod clock_tests {
    use super::*;
    use Duration as D;

    #[test]
    fn ponder_limits_count_only_time_since_first_hit() {
        let limits = Limits {
            max_depth: 64,
            time: None,
            nodes: Some(4096),
        };
        for early_hit in [false, true] {
            let mut c = SearchControl::with_ponder(&limits, true);
            Arc::get_mut(&mut c).unwrap().start -= D::from_secs(10);
            c.nodes.store(1024, Ordering::Relaxed);
            if early_hit {
                c.ponderhit();
            }
            c.set_times(Some(D::from_millis(100)), Some(D::from_millis(250)));
            if !early_hit {
                assert!(c.is_pondering());
                assert!(!c.past_soft(0.5, Instant::now()));
                assert!(!c.past_hard(Instant::now()));
                c.ponderhit();
            }
            let hit = *c.ponder_hit.as_ref().unwrap().get().unwrap();
            c.ponderhit();
            assert!(!c.is_pondering());
            assert_eq!(c.nodes.load(Ordering::Relaxed), 1024);
            assert_eq!(c.node_limit, 4096);
            let at = |ms| hit + D::from_millis(ms);
            assert!(!c.past_hard(c.start));
            for (factor, end) in [(0.5, 50), (1.0, 100), (1.5, 150)] {
                assert!(!c.past_soft(factor, at(end - 1)));
                assert!(c.past_soft(factor, at(end)));
            }
            assert!(!c.past_hard(at(249)));
            assert!(c.past_hard(at(250)));
        }
    }

    #[test]
    fn ordinary_search_ignores_hits() {
        let c = SearchControl::new(&Limits::time(D::from_millis(100)));
        c.ponderhit();
        assert!(!c.is_pondering());
        assert!(!c.past_hard(c.start + D::from_millis(99)));
        assert!(c.past_hard(c.start + D::from_millis(100)));
    }
}
