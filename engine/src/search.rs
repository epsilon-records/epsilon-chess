//! Principal-variation search with iterative deepening and aspiration windows.
//!
//! # The idea in brief
//!
//! The search tries moves for both sides to some depth and scores the final positions with
//! [`evaluate`]. All scores are relative to the side to move, so a position's score is the
//! negative of its best reply's score ("negamax").
//!
//! Alpha-beta carries two bounds. `alpha` is the score the side to move can already count on
//! elsewhere, and `beta` is the score the opponent can already hold it to. A move that scores
//! at least `beta` ends the node (a "cutoff" or "fail high"), because the opponent will avoid
//! this position. A node where no move beats `alpha` "fails low". Cutoffs save the most work
//! when the best move is tried first, so much of this file is about move ordering.
//!
//! Principal-variation search (PVS) trusts that ordering. The first move gets the full window
//! and later moves get a null window (`beta == alpha + 1`), which only asks "is this better?".
//! A surprise is searched again with the full window. Nodes with an open window are PV nodes,
//! and their best line is the principal variation.
//!
//! Iterative deepening searches to depth 1, 2, 3 and so on. Each pass fills the transposition
//! table and history tables that order the next one, and the engine always has a move ready
//! when time runs out.
//!
//! # What is implemented
//!
//! * Pruning and reductions: transposition-table cutoffs, null move, reverse futility,
//!   razoring, ProbCut, futility, late-move pruning, history pruning, SEE pruning, late-move
//!   reductions and internal iterative reductions.
//! * Extensions: check and singular extensions (with multi-cut).
//! * Move ordering: transposition-table move, captures by victim value and capture history,
//!   killers, counter-moves, and quiets by butterfly and continuation histories.
//! * A pawn-structure correction history that adjusts the static evaluation.
//! * Quiescence search, which resolves captures and checks at the leaves so that no position is
//!   evaluated in the middle of an exchange.
//! * Several threads searching together (lazy SMP) through a shared, lock-free transposition
//!   table.
//!
//! The numeric margins below are tuning constants. Unless a comment gives a reason, the
//! repository records none, and changing one calls for an Elo test (see `docs/elo.md`).
//!
//! # Score ranges
//!
//! | Range (absolute value) | Meaning |
//! | --- | --- |
//! | up to `TB_WIN - MAX_PLY` | evaluation in centipawns |
//! | just below [`TB_WIN`] | tablebase win, less the plies to reach it |
//! | [`MATE_THRESHOLD`] to [`MATE`] | forced mate, less the plies to deliver it |

use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, OnceLock};
use std::time::{Duration, Instant};

use crate::board::Board;
use crate::eval::evaluate;
use crate::types::*;

/// The score for delivering mate at the root. A mate `n` plies away scores `MATE - n`, so
/// shorter mates are preferred.
pub const MATE: i32 = 1_000_000;
/// Scores at least this far from zero are forced mates.
pub const MATE_THRESHOLD: i32 = MATE - 1_000;
/// A bound beyond every real score. It is not `i32::MAX`, so that negating it and adding small
/// margins cannot overflow.
pub const INFINITY: i32 = MATE + 1;
/// Base score of a tablebase win: a won (or lost) position, not a mate in N. The probe code
/// subtracts the ply, so actual tablebase scores lie just inside this value.
pub const TB_WIN: i32 = MATE_THRESHOLD - 1_000;
/// The deepest line searched, in plies from the root, and the size of the per-ply stack.
pub const MAX_PLY: usize = 128;

/// When a search must end. Any combination of limits can apply, and the first one reached wins.
#[derive(Clone, Copy, Debug)]
pub struct Limits {
    /// The last iterative-deepening depth, in plies.
    pub max_depth: u32,
    /// Wall-clock budget, or `None` for no limit.
    pub time: Option<Duration>,
    /// Total node budget over all threads. It is checked about every 1024 nodes per thread, so
    /// a search can overrun it slightly.
    pub nodes: Option<u64>,
}

impl Limits {
    /// Limits a search by depth only.
    pub fn depth(d: u32) -> Limits {
        Limits {
            max_depth: d,
            time: None,
            nodes: None,
        }
    }
    /// Limits a search by time, with a depth cap of 64.
    pub fn time(t: Duration) -> Limits {
        Limits {
            max_depth: 64,
            time: Some(t),
            nodes: None,
        }
    }
}

/// One analysed root move with the line expected to follow it.
#[derive(Clone, Debug)]
pub struct SearchLine {
    /// The root move.
    pub mv: Move,
    /// Centipawns from the root side's point of view.
    pub score: i32,
    /// The principal variation, starting with `mv`.
    pub pv: Vec<Move>,
    /// The iteration that produced this result.
    pub depth: u32,
    /// Nodes searched so far by the reporting thread or, in progress reports, by all threads.
    pub nodes: u64,
}

impl SearchLine {
    /// Moves until mate when the root side mates by force; negative when it is mated.
    pub fn mate_in(&self) -> Option<i32> {
        mate_in(self.score)
    }
}

/// Converts a score to full moves until mate, or `None` if it is not a mate score. The result
/// is negative when the side to move is the one being mated.
pub fn mate_in(score: i32) -> Option<i32> {
    if score.abs() < MATE_THRESHOLD {
        return None;
    }
    // `MATE - |score|` is in plies. Rounding up counts the mating side's own moves.
    let moves = (MATE - score.abs() + 1) / 2;
    Some(if score > 0 { moves } else { -moves })
}

// MARK: Transposition table
// The search reaches the same position through many move orders. The table remembers what was
// learnt about each, both to skip repeated work and to try the best move first.

/// The entry holds only a static evaluation, with no search result.
const NONE_BOUND: u8 = 0;
/// The score is exact: it lay strictly between alpha and beta. The value is `LOWER | UPPER`, so
/// `bound & LOWER != 0` accepts exact scores too.
const EXACT: u8 = 3;
/// The true score is at least this, from a fail high.
const LOWER: u8 = 1;
/// The true score is at most this, from a fail low.
const UPPER: u8 = 2;

/// The unpacked contents of one table slot.
#[derive(Clone, Copy)]
struct TtEntry {
    /// Best or refuting move, or `Move::NONE` if none is known.
    mv: Move,
    /// Score as adjusted by [`score_to_tt`].
    score: i32,
    /// Uncorrected static evaluation.
    eval: i32,
    /// Remaining depth it was searched to, or -1 for an evaluation-only entry.
    depth: i32,
    /// One of the four bound constants.
    bound: u8,
}

/// Positions already searched: best move, score with its bound, depth and static evaluation.
///
/// Each slot is two atomics (key xor data, data), so threads share it without locks. If two
/// threads write one slot at the same time, a reader can see halves of two different entries.
/// XORing them then gives the wrong key, and the read counts as a miss instead of returning
/// corrupt data.
pub struct TranspositionTable {
    /// `[key ^ data, data]` pairs. The length is a power of two.
    slots: Vec<[AtomicU64; 2]>,
    /// `slots.len() - 1`, which maps a hash to a slot with a single AND.
    mask: usize,
    /// Counts calls to [`TranspositionTable::clear`]. Nothing reads it.
    generation: AtomicU64,
}

impl TranspositionTable {
    /// Size used when the caller does not choose one.
    pub const DEFAULT_MB: usize = 16;

    /// Allocates a table of at most `megabytes` MiB, rounded down to a power of two slots. The
    /// minimum is 1 MiB.
    pub fn new(megabytes: usize) -> Self {
        // Each slot takes 16 bytes.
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

    /// The table's actual size in MiB.
    pub fn megabytes(&self) -> usize {
        self.slots.len() * 16 / (1024 * 1024)
    }

    /// Packs an entry into 64 bits.
    ///
    /// Layout from bit 0: move 18 bits, bound 2, depth 8 (biased by 1), score 18 (offset) and
    /// evaluation 18 (offset).
    ///
    /// Eighteen bits hold values up to 131,071 either way. That covers any evaluation, and
    /// [`shrink_score`] moves mate and tablebase scores into the same range.
    fn pack(e: TtEntry) -> u64 {
        let biased = |v: i32| (shrink_score(v) + 131_071) as u64 & 0x3_FFFF;
        (e.mv.0 as u64 & 0x3_FFFF)
            | (e.bound as u64) << 18
            | ((e.depth + 1).clamp(0, 255) as u64) << 20
            | biased(e.score) << 28
            | biased(e.eval) << 46
    }

    /// Reverses [`TranspositionTable::pack`].
    fn unpack(d: u64) -> TtEntry {
        let un = |v: u64| expand_score((v & 0x3_FFFF) as i32 - 131_071);
        TtEntry {
            mv: Move((d & 0x3_FFFF) as u32),
            bound: ((d >> 18) & 3) as u8,
            depth: ((d >> 20) & 0xFF) as i32 - 1,
            score: un(d >> 28),
            eval: un(d >> 46),
        }
    }

    /// Looks up a position by its Zobrist hash.
    #[inline(always)]
    fn probe(&self, key: u64) -> Option<TtEntry> {
        let slot = &self.slots[key as usize & self.mask];
        // Relaxed ordering suffices because the XOR check validates the pair, whatever order
        // the two halves become visible in. An all-zero data word marks an empty slot.
        let data = slot[1].load(Ordering::Relaxed);
        let check = slot[0].load(Ordering::Relaxed);
        (data != 0 && check ^ data == key).then(|| Self::unpack(data))
    }

    /// Saves an entry. A different position in the slot is always replaced.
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

    /// Permille of slots in use, as UCI reports it, estimated from the first 1000 slots. Hashes
    /// are uniformly distributed, so any sample is representative.
    pub fn hashfull(&self) -> u32 {
        let n = self.slots.len().min(1000);
        (self.slots[..n]
            .iter()
            .filter(|s| s[1].load(Ordering::Relaxed) != 0)
            .count()
            * 1000
            / n) as u32
    }

    /// Empties the table, for a new game.
    pub fn clear(&self) {
        for s in &self.slots {
            s[0].store(0, Ordering::Relaxed);
            s[1].store(0, Ordering::Relaxed);
        }
        self.generation.fetch_add(1, Ordering::Relaxed);
    }
}

/// Scores at least this far from zero are tablebase results or mates.
const DECISIVE: i32 = TB_WIN - MAX_PLY as i32;
/// Distance by which [`shrink_score`] moves decisive scores towards zero, so that [`MATE`]
/// becomes 131,000.
const DECISIVE_SHIFT: i32 = MATE - 131_000;

/// Fits a score into the table's 18 bits without losing the distance to mate.
///
/// No evaluation or proven result lies in the wide gap below the decisive scores, so it is cut
/// out. The rare value inside it, such as the average that reverse futility pruning returns, is
/// limited to just below the moved scores, about 128,000.
#[inline(always)]
fn shrink_score(score: i32) -> i32 {
    if score.abs() >= DECISIVE {
        score - score.signum() * DECISIVE_SHIFT
    } else {
        let limit = DECISIVE - DECISIVE_SHIFT - 1;
        score.clamp(-limit, limit)
    }
}

/// Reverses [`shrink_score`].
#[inline(always)]
fn expand_score(score: i32) -> i32 {
    if score.abs() >= DECISIVE - DECISIVE_SHIFT {
        score + score.signum() * DECISIVE_SHIFT
    } else {
        score
    }
}

/// Converts a mate score from "plies from the root" to "plies from this node" before storing
/// it.
///
/// The same position can be reached at different plies, so an entry may not depend on where it
/// was found.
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

/// Reverses [`score_to_tt`] for a node at `ply`.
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
///
/// The atomics use relaxed ordering throughout. Each is an independent flag or counter, and no
/// thread relies on seeing one before another.
pub struct SearchControl {
    /// Set to end the search. Threads notice it within about 1024 nodes.
    pub stop: AtomicBool,
    /// The moment of the UCI `ponderhit`, for ponder searches only.
    ///
    /// Pondering means thinking on the opponent's time about the reply we expect. The clock
    /// starts when that reply is actually played. The hit is recorded once, even if it arrives
    /// before worker setup.
    ponder_hit: Option<OnceLock<Instant>>,
    /// When the control was created.
    start: Instant,
    /// Milliseconds from start or ponder hit at which the search must stop; u64::MAX for none.
    hard_ms: AtomicU64,
    /// Milliseconds from start or ponder hit after which no new iteration starts; u64::MAX for none.
    soft_ms: AtomicU64,
    /// Node budget over all threads; `u64::MAX` for none.
    node_limit: u64,
    /// Nodes searched by all threads. Threads add to it in batches, so it lags slightly.
    pub nodes: AtomicU64,
    /// Successful tablebase probes by all threads.
    pub tb_hits: AtomicU64,
}

impl SearchControl {
    /// Starts the clock for an ordinary search.
    pub fn new(limits: &Limits) -> Arc<SearchControl> {
        Self::with_ponder(limits, false)
    }

    /// Starts a search that, if `ponder` is set, has no time limit until
    /// [`SearchControl::ponderhit`].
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

    /// Sets the time limits, measured from now: `soft` ends iterative deepening, `hard` ends
    /// the search.
    ///
    /// Two limits are used because an unfinished iteration is mostly wasted. After the soft
    /// limit no new one begins, while the hard limit protects the clock.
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

    /// Milliseconds since the search was created, including time spent pondering.
    pub fn elapsed_ms(&self) -> u64 {
        self.start.elapsed().as_millis() as u64
    }

    /// Time since the search was created, including time spent pondering.
    pub fn elapsed(&self) -> Duration {
        self.start.elapsed()
    }

    /// Whether this is a ponder search still waiting for the opponent's move.
    pub fn is_pondering(&self) -> bool {
        self.ponder_hit
            .as_ref()
            .is_some_and(|hit| hit.get().is_none())
    }

    /// Records that the expected move was played, which starts the time budget. Repeated calls
    /// and calls on an ordinary search do nothing.
    pub fn ponderhit(&self) {
        if let Some(hit) = &self.ponder_hit {
            hit.get_or_init(Instant::now);
        }
    }

    /// Milliseconds of budget used by `now`, or `None` while still pondering.
    fn budget_ms(&self, now: Instant) -> Option<u64> {
        let start = match &self.ponder_hit {
            Some(hit) => *hit.get()?,
            None => self.start,
        };
        Some(now.saturating_duration_since(start).as_millis() as u64)
    }

    /// Whether the soft limit, scaled by `factor`, has passed.
    fn past_soft(&self, factor: f64, now: Instant) -> bool {
        let soft = self.soft_ms.load(Ordering::Relaxed);
        soft != u64::MAX
            && self
                .budget_ms(now)
                .is_some_and(|ms| ms as f64 >= soft as f64 * factor)
    }

    /// Whether the hard limit has passed.
    fn past_hard(&self, now: Instant) -> bool {
        let hard = self.hard_ms.load(Ordering::Relaxed);
        hard != u64::MAX && self.budget_ms(now).is_some_and(|ms| ms >= hard)
    }
}

// MARK: Reductions

/// Base late-move reduction in plies, indexed by `[depth][move number]`.
///
/// With good ordering, a move that comes late in the list is unlikely to be best, so it is
/// first searched less deeply. The reduction grows with the logarithm of both the depth and the
/// move number. The table is built on first use because `ln` is not available in `const fn`.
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
// Histories remember which moves caused cutoffs elsewhere in the tree, on the assumption that a
// move that was strong in one position is often strong in similar ones.

/// Bound on the magnitude of every move history entry. It fits in an `i16`.
const HISTORY_MAX: i32 = 16_384;
/// Buckets per side in the correction history. It must be a power of two.
const CORRECTION_SIZE: usize = 16_384;

/// Moves an entry towards `bonus` by an amount that shrinks as the entry nears [`HISTORY_MAX`].
///
/// The decay keeps entries within bounds without clamping and lets recent results outweigh old
/// ones.
#[inline(always)]
fn gravity(entry: &mut i32, bonus: i32) {
    let b = bonus.clamp(-HISTORY_MAX, HISTORY_MAX);
    *entry += b - *entry * b.abs() / HISTORY_MAX;
}

/// [`gravity`] for the 16-bit continuation table.
#[inline(always)]
fn gravity16(entry: &mut i16, bonus: i32) {
    let mut v = i32::from(*entry);
    gravity(&mut v, bonus);
    *entry = v as i16;
}

/// The reward for a cutoff. Deeper searches are stronger evidence, up to a cap.
fn history_bonus(depth: i32) -> i32 {
    (170 * depth - 80).min(1600)
}

/// Per-thread move-ordering memory.
///
/// Threads do not share it, which avoids contention and makes them explore differently. The
/// tables are flat vectors, indexed as described on each field.
struct Histories {
    /// `[side][from][to]`: how well this quiet move has done anywhere.
    butterfly: Vec<i32>,
    /// `[moved piece][to][captured kind]`: how well this capture has done.
    capture: Vec<i32>,
    /// `[previous piece * 64 + previous to][piece * 64 + to]`: how well this move has done
    /// after that one. There are 12 * 64 = 768 combinations for each move.
    continuation: Vec<i16>,
    /// `[previous piece][previous to]`: the last quiet move that refuted that one.
    counter: Vec<Move>,
    /// `[side][pawn key bucket]`: average error of the static evaluation in centipawns, scaled
    /// by 256.
    correction: Vec<i32>,
}

impl Histories {
    /// Allocates empty tables, about 1.4 MB per thread.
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

/// What the search keeps for each ply of the line being examined.
#[derive(Clone, Copy, Default)]
struct Frame {
    /// Corrected static evaluation, or `-INFINITY` when in check.
    eval: i32,
    /// Piece * 64 + to of the move made from this ply, or [`NO_MOVE_SLOT`] for none or a null
    /// move.
    moved: usize,
    /// The move left out by a singular-extension test at this ply, or `Move::NONE`.
    excluded: Move,
    /// The last two quiet moves that caused a cutoff at this ply. Sibling positions often share
    /// the same refutation.
    killers: [Move; 2],
}

/// Receives progress reports during a search.
pub type InfoFn<'a> = dyn FnMut(&SearchInfo) + 'a;

/// One line of `info` output: a finished iteration, or an aspiration window that failed.
#[derive(Clone, Debug)]
pub struct SearchInfo {
    /// Iteration depth in plies.
    pub depth: u32,
    /// The deepest ply reached, including extensions and quiescence.
    pub seldepth: u32,
    /// Rank of this line when several are requested, starting at 1.
    pub multipv: usize,
    /// Score from the root side's point of view, in centipawns or as a mate score.
    pub score: i32,
    /// Some(true) for a lower bound (fail high), Some(false) for an upper bound.
    pub bound: Option<bool>,
    /// Nodes searched by all threads.
    pub nodes: u64,
    /// Time since the search began.
    pub time: Duration,
    /// Permille of the transposition table in use.
    pub hashfull: u32,
    /// Successful tablebase probes.
    pub tb_hits: u64,
    /// The expected line, starting with the root move.
    pub pv: Vec<Move>,
}

/// Root options that the UCI front end sets.
#[derive(Clone, Debug)]
pub struct RootOptions {
    /// How many of the best root moves to report, each with an exact score.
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

/// One thread's search: its own histories and stack, plus shared handles to the table and
/// control.
pub struct Searcher {
    /// The table shared with the other threads.
    tt: Arc<TranspositionTable>,
    /// The stop flag, clocks and counters shared with the other threads.
    pub control: Arc<SearchControl>,
    /// Nodes searched by this thread.
    pub nodes: u64,
    /// The deepest ply reached in the current iteration.
    pub seldepth: usize,
    /// Set once this thread has seen a reason to stop. Scores returned after that are
    /// meaningless, so every caller checks it before using one.
    pub stopped: bool,
    /// Set from outside (UCI "stop") to end the search early. Kept for callers that predate
    /// `control`; either flag stops the search.
    pub stop: Arc<AtomicBool>,
    /// Move-ordering memory.
    h: Histories,
    /// One frame per ply, with spare room for writes a few plies ahead.
    stack: Vec<Frame>,
    /// Probes Syzygy tablebases when set. It returns win/draw/loss from the side to move: 2
    /// win, 1 win spoilt by the fifty-move rule, 0 draw, -1 and -2 the matching losses. The UCI
    /// build never sets it (see `docs/classical-audit.md`).
    pub tb_probe: Option<fn(&Board) -> Option<i32>>,
    /// Largest piece count, kings included, that the tablebases cover.
    pub tb_max_pieces: u32,
    /// Minimum depth for probing positions with exactly `tb_max_pieces` pieces, whose tables
    /// are the largest and slowest.
    pub tb_probe_depth: i32,
    /// Nodes not yet added to the shared counter.
    pending_nodes: u64,
    /// Called on the main thread for each root move after a few seconds (UCI `currmove`).
    pub currmove: Option<fn(Move, usize)>,
    /// Whether this is the reporting thread.
    is_main: bool,
}

/// Marks a [`Frame`] whose move is absent or null, so it has no history slot.
const NO_MOVE_SLOT: usize = usize::MAX;

impl Searcher {
    /// A single-threaded searcher with its own default-sized table.
    pub fn new(limits: &Limits) -> Searcher {
        Searcher::with_table(
            Arc::new(TranspositionTable::new(TranspositionTable::DEFAULT_MB)),
            SearchControl::new(limits),
        )
    }

    /// A searcher that shares a table and control with others.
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

    /// The transposition table in use.
    pub fn table(&self) -> &Arc<TranspositionTable> {
        &self.tt
    }

    /// Whether to abandon the search. Reading the clock is slow compared with a node, so the
    /// real test runs only once every 1024 nodes.
    #[inline(always)]
    fn out_of_time(&mut self) -> bool {
        if self.stopped {
            return true;
        }
        if self.nodes & 1023 == 0 {
            let c = &self.control;
            // `fetch_add` returns the old value, so add our batch again to get the new total.
            let total =
                c.nodes.fetch_add(self.pending_nodes, Ordering::Relaxed) + self.pending_nodes;
            self.pending_nodes = 0;
            if c.stop.load(Ordering::Relaxed)
                || self.stop.load(Ordering::Relaxed)
                || c.past_hard(Instant::now())
                || total >= c.node_limit
            {
                self.stopped = true;
                // Tell the other threads.
                c.stop.store(true, Ordering::Relaxed);
            }
        }
        self.stopped
    }

    /// Counts one visited node.
    #[inline(always)]
    fn count_node(&mut self) {
        self.nodes += 1;
        self.pending_nodes += 1;
    }

    /// Publishes nodes counted since the last batch.
    fn flush_nodes(&mut self) {
        self.control
            .nodes
            .fetch_add(self.pending_nodes, Ordering::Relaxed);
        self.pending_nodes = 0;
    }

    // MARK: Evaluation with correction
    // The static evaluation is wrong in systematic ways for some pawn structures. When a search
    // disagrees with it, the difference is remembered per structure and applied next time.

    /// The static evaluation adjusted by the learnt error for this side and pawn structure. The
    /// clamp keeps it out of the tablebase and mate ranges.
    fn corrected_eval(&self, b: &Board, raw: i32) -> i32 {
        let i = b.side * CORRECTION_SIZE + (b.pawn_key() as usize & (CORRECTION_SIZE - 1));
        (raw + self.h.correction[i] / 256).clamp(-TB_WIN + 1, TB_WIN - 1)
    }

    /// Blends a new error of `diff` centipawns into the running average.
    ///
    /// It is an exponential moving average with weight `weight / 256`, so deeper searches count
    /// for more. The stored error is limited to 256 centipawns.
    fn update_correction(&mut self, b: &Board, depth: i32, diff: i32) {
        let i = b.side * CORRECTION_SIZE + (b.pawn_key() as usize & (CORRECTION_SIZE - 1));
        let weight = (depth + 1).min(16);
        let e = &mut self.h.correction[i];
        *e = ((*e * (256 - weight) + diff * 256 * weight) / 256).clamp(-256 * 256, 256 * 256);
    }

    // MARK: Ordering

    /// Index of a move as (piece, destination), for the continuation and counter tables. It
    /// must be called before the move is made.
    fn piece_slot(b: &Board, m: Move) -> usize {
        b.mailbox[m.from()] as usize * 64 + m.to()
    }

    /// Ordering score of a quiet move: its butterfly history, plus its history as a reply to
    /// the opponent's last move and as a follow-up to our own previous one.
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

    /// Ordering score of a capture or promotion.
    ///
    /// The most valuable victim comes first and capture history decides between similar ones.
    /// The victim is weighted so that history (at most 1,024 after division) cannot outweigh a
    /// pawn (1,600). A promotion that captures nothing counts as taking a pawn.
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

    /// Fills `scores` with one ordering score per move, higher first.
    ///
    /// The bands are, from the top: the table's move, sound captures and queen promotions, two
    /// killers, the counter-move, sound quiet moves, quiet moves that lose material, losing
    /// captures and underpromotions. The gaps between bands are far larger than any score
    /// within them.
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
                // The small allowance treats bishop for knight as an even trade.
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
                // Prefer moving an attacked piece away, and put a quiet move into a losing
                // exchange last.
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

    /// Moves the best remaining move to index `i` and returns it.
    ///
    /// This is one step of a selection sort. A cutoff usually comes after a few moves, so
    /// sorting the whole list up front would waste work.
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

    /// Rewards the quiet move that caused a cutoff and penalises the quiet moves tried before
    /// it. `quiets` includes `best`.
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
            // Every move in the list was given a chance, so those that failed to cut off are
            // marked down.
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

    /// Adjusts the history of a capture or promotion. The index matches `capture_score`.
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

    /// Score once the halfmove clock has reached 100: normally a draw. A mating move ends the
    /// game before the clock can trigger a draw, so checkmate takes precedence.
    fn halfmove_score(b: &mut Board, in_check: bool, ply: usize) -> i32 {
        if in_check && !b.has_legal_move() {
            -(MATE - ply as i32)
        } else {
            0
        }
    }

    // MARK: Alpha-beta

    /// Searches a position to `depth` plies and returns its score for the side to move.
    ///
    /// The result is "fail-soft": it can lie outside `alpha..beta` and is then an upper or
    /// lower bound on the true score.
    ///
    /// * `ply` is the distance from the root. It indexes the stack and sets mate distances.
    /// * `pv` receives the best line found from here, and is left empty if no move beats alpha.
    /// * `cut_node` says that a cutoff is expected here. In a null-window search, nodes that
    ///   should fail high alternate with nodes that should fail low. A wrong guess costs time,
    ///   not correctness.
    ///
    /// The order of the steps below matters. Exact game results come first, then the table,
    /// then pruning that needs no moves, and finally the move loop.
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
        // Outside the principal variation the window is null, with no integer between its
        // bounds.
        let pv_node = beta - alpha > 1;
        let root = ply == 0;
        let in_check = b.in_check();
        // Check extension: replies to a check are forced, so look one ply further. The ply
        // limit stops long series of checks from extending without end.
        let depth = if in_check && ply < MAX_PLY / 2 {
            depth.max(0) + 1
        } else {
            depth
        };
        if depth <= 0 {
            // Out of depth: settle captures before trusting an evaluation.
            return self.quiescence(b, alpha, beta, ply);
        }
        self.count_node();
        if self.out_of_time() {
            return 0;
        }
        self.seldepth = self.seldepth.max(ply);
        // The per-ply stack is almost full.
        if ply >= MAX_PLY - 1 {
            return if in_check {
                0
            } else {
                self.corrected_eval(b, evaluate(b))
            };
        }

        if !root {
            // Draws by rule. These come before the table, whose entries know nothing of the
            // history that led here.
            if b.halfmove >= 100 {
                return Self::halfmove_score(b, in_check, ply);
            }
            if b.is_repetition() || b.has_insufficient_material() {
                return 0;
            }
            // Mate distance pruning. The worst outcome here is being mated now and the best is
            // mating on the next ply. If a mate already found elsewhere is at least as short,
            // nothing below this node can matter.
            alpha = alpha.max(-(MATE - ply as i32));
            beta = beta.min(MATE - ply as i32 - 1);
            if alpha >= beta {
                return alpha;
            }
        }

        // During a singular-extension test one move is left out, so the stored result for the
        // full position does not apply.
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
            // Reuse a result that was searched at least as deeply, if its bound settles this
            // window. PV nodes go on so that the line stays complete. Near the fifty-move limit
            // the entry may come from a position with more moves to spare.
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
                // The tables assume a fresh halfmove clock and no castling rights.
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
                                // The result is exact, so rank it above searches of this depth.
                                depth: (depth + 6).min(MAX_PLY as i32),
                                bound,
                            },
                        );
                        return score;
                    }
                }
            }
        }

        // Static evaluation. It guides the pruning below and is meaningless in check, where the
        // threat has to be answered first.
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
            // A table score is a better estimate when its bound points the right way: it comes
            // from a search rather than from counting features.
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
            // Save the evaluation in case another path reaches this position first.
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
        // Whether our position got better since our last turn. If so, a score above beta is
        // easier to believe, so those margins shrink, and late moves deserve a fuller look, so
        // fewer are skipped or reduced.
        let improving = !in_check
            && ply >= 2
            && self.stack[ply - 2].eval != -INFINITY
            && self.stack[ply].eval > self.stack[ply - 2].eval;
        // Killers belong to siblings, so clear the ones left by a cousin's subtree.
        self.stack[ply + 1].killers = [Move::NONE; 2];
        self.stack[ply + 2].excluded = Move::NONE;

        let side = b.side;
        // Whole-node pruning: decide without trying every move. It is skipped in PV nodes,
        // where accuracy matters most, and in check, where the evaluation is meaningless.
        if !pv_node && !in_check && excluded == Move::NONE {
            // Razoring: far below alpha, check whether captures can recover.
            if depth <= 3 && eval + 450 + 250 * depth * depth < alpha {
                let q = self.quiescence(b, alpha - 1, alpha, ply);
                if q < alpha && q.abs() < TB_WIN {
                    return q;
                }
            }
            // Reverse futility: so far above beta that a few plies are unlikely to lose the
            // lead.
            if depth <= 8
                && eval < TB_WIN
                && eval - (75 * (depth - i32::from(improving))).max(0) >= beta
            {
                // Return a value between the two, since the evaluation itself is unproven.
                return (eval + beta) / 2;
            }
            // Null move: if passing still fails high, a real move will too. The exceptions are
            // zugzwang positions, which are common when only pawns are left, and two passes in
            // a row, which prove nothing.
            let last_null = b.last_move() == Some(Move::NONE);
            if cut_node
                && depth >= 3
                && eval >= beta
                && !last_null
                && b.has_non_pawn_material(side)
                && beta > -TB_WIN
            {
                // Reduce more when the depth is greater or the lead is larger.
                let r = 3 + depth / 4 + ((eval - beta) / 200).min(3);
                // A pass leaves no move for the continuation history.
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
                    // A mate found after passing is not proven for real play, so claim only
                    // beta.
                    return if score >= TB_WIN { beta } else { score };
                }
            }
            // ProbCut: a capture that beats beta by a margin at reduced depth very probably
            // beats beta at full depth too. The table can rule this out beforehand.
            let pc_beta = beta + 200 - 50 * i32::from(improving);
            if depth >= 5
                && beta.abs() < TB_WIN
                && !tt_score.is_some_and(|s| tt.unwrap().depth >= depth - 3 && s < pc_beta)
            {
                let mut list = MoveList::new();
                b.generate(&mut list, true);
                let mut child = Vec::new();
                for &m in list.as_slice() {
                    // The exchange itself has to bring the evaluation up to the raised bound.
                    if m == excluded || !b.see_ge(m, pc_beta - eval) {
                        continue;
                    }
                    self.stack[ply].moved = Self::piece_slot(b, m);
                    b.make(m);
                    if b.left_king_in_check() {
                        b.unmake();
                        continue;
                    }
                    // Check cheaply with quiescence before paying for the reduced search.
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

        // Internal iterative reduction: without a table move, ordering here is poor. Searching
        // one ply less is cheaper, and leaves a move for the next iteration.
        let mut depth = depth;
        if depth >= 4 && tt_move == Move::NONE && excluded == Move::NONE && (pv_node || cut_node) {
            depth -= 1;
        }

        // The main move loop.
        let mut list = MoveList::new();
        b.generate(&mut list, false);
        let moves = list.as_mut_slice();
        let mut scores = Vec::with_capacity(moves.len());
        self.score_moves(b, moves, ply, tt_move, &mut scores);

        // `alpha` rises as moves improve on it. The original value decides the bound at the
        // end.
        let alpha_start = alpha;
        let mut best = -INFINITY;
        let mut best_move = Move::NONE;
        // Counts legal moves that were actually searched, not those pruned before being made.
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
            // `is_capture` includes en passant, because `captured` does.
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

            // Pruning of late moves, once a move that does not lose has been found. Moves here
            // are skipped without being searched, so it stays off where zugzwang is likely.
            if !root && best > -TB_WIN && b.has_non_pawn_material(side) {
                // The depth this move would get after reduction, which is a fairer measure of
                // how much a search of it could reveal.
                let lmr_depth =
                    (depth - 1 - i32::from(lmr[depth.min(63) as usize][(legal + 1).min(63)]))
                        .max(0);
                if is_quiet && !quiet_check {
                    // Late-move pruning: after enough moves have failed, the remaining quiets
                    // are skipped. The limit grows with depth and halves when the position is
                    // not improving.
                    if legal >= ((4 + 2 * depth * depth) / (2 - i32::from(improving))) as usize {
                        skip_quiets = true;
                        continue;
                    }
                    // Futility: even a sizeable positional gain would not reach alpha.
                    if !in_check
                        && alpha.abs() < TB_WIN
                        && lmr_depth <= 8
                        && eval + 90 + 110 * lmr_depth + history / 64 <= alpha
                    {
                        continue;
                    }
                    // History pruning: this move has failed repeatedly elsewhere.
                    if lmr_depth <= 3 && history < -2_000 * depth {
                        continue;
                    }
                    // The move gives up more material than the remaining depth is likely to win
                    // back.
                    if !b.see_ge(m, -25 * lmr_depth * lmr_depth) {
                        continue;
                    }
                } else if !is_quiet && depth <= 8 && !b.see_ge(m, -90 * depth) {
                    continue;
                }
            }

            // Singular extension: if every other move fails well below the table score, the
            // table move is the only good one and gets searched deeper. The test searches this
            // same node again, at about half depth, with that move left out.
            let mut extension = 0;
            if !root && m == tt_move && depth >= 7 && excluded == Move::NONE && ply < MAX_PLY / 2 {
                if let (Some(e), Some(s)) = (tt, tt_score) {
                    if e.depth >= depth - 3 && e.bound & LOWER != 0 && s.abs() < TB_WIN {
                        // The bar the other moves have to reach, lower at greater depth.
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
                            // Not singular, and expected to fail high anyway: spend less on it.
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
            // The side to move has changed, so this asks whether our move gave check.
            let gives_check = b.in_check();
            let new_depth = depth - 1 + extension;

            let mut score;
            // The first move is expected to be best and sets the bar with the full window.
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
                // Late-move reductions: search unpromising moves less deeply first. Sound
                // captures and queen promotions are exempt. The base value is adjusted by how
                // likely the move is to matter.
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
                    // Keep at least one ply of search.
                    r = r.clamp(0, new_depth - 1);
                }
                // Null-window search: is this move better than the best so far?
                score = -self.search(
                    b,
                    new_depth - r,
                    -alpha - 1,
                    -alpha,
                    ply + 1,
                    &mut child_pv,
                    true,
                );
                // It beat alpha despite the reduction, so check it at full depth.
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
                // It is a new best move in a PV node, so find its exact score.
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

        // No legal move was searched. With a move excluded, it was the only one, so report a
        // fail low. Otherwise the game is over by checkmate or stalemate.
        if legal == 0 {
            if excluded != Move::NONE {
                return alpha;
            }
            return if in_check { -(MATE - ply as i32) } else { 0 };
        }

        // Teach the histories which move refuted this position and which did not.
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
                // The best move of a failed-low node is unknown. `best_move` is then NONE and
                // the store keeps any move the slot already had.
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
            // Learn how far the static evaluation was off. A best move that wins material says
            // nothing about the evaluation of the quiet position, so those are left out.
            let best_quiet = best_move == Move::NONE
                || (b.captured(best_move) == NO_PIECE && best_move.promotion().is_none());
            if !in_check && best_quiet && best.abs() < TB_WIN {
                let static_eval = self.stack[ply].eval;
                // A bound only shows an error if it lies on the far side of the evaluation. A
                // lower bound below it, for example, is consistent with the evaluation being
                // right.
                let fits = !(bound == LOWER && best <= static_eval)
                    && !(bound == UPPER && best >= static_eval);
                if fits {
                    self.update_correction(b, depth, best - static_eval);
                }
            }
        }
        best
    }

    /// Quiescence search: plays out captures, queen promotions and check evasions until the
    /// position is quiet enough to evaluate.
    ///
    /// Stopping a search in the middle of an exchange would count a captured piece as lost or
    /// won for good (the "horizon effect"). There is no depth limit. It ends because captures
    /// run out, and the ply limit covers long series of checks. It reads the transposition
    /// table but does not write to it.
    fn quiescence(&mut self, b: &mut Board, mut alpha: i32, beta: i32, ply: usize) -> i32 {
        self.count_node();
        if self.out_of_time() {
            return 0;
        }
        self.seldepth = self.seldepth.max(ply);
        let in_check = b.in_check();
        // Detect stalemate, which generating only captures would miss. The full legality test
        // is slow, so first look for any king step onto an unattacked square, since one legal
        // move is enough. That test is exact when not in check: vacating the king square cannot
        // uncover a slider attack on a neighboring destination, because such a slider would
        // already give check.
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
        // Dead positions such as king and knight against king. The quick test for pawns, rooks
        // and queens avoids scanning all squares in ordinary middlegames.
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
        // Any stored depth is good enough here, since quiescence is shallower than every
        // search.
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

        // In check there is no "do nothing" option, so every evasion is tried and finding none
        // means checkmate.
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

        // "Stand pat": the side to move need not capture anything, so the evaluation is a lower
        // bound on its score. This assumes that some quiet move is at least as good as passing.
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
        // Only captures that might improve on standing pat are worth trying.
        let mut best = stand_pat;
        for i in 0..moves.len() {
            let m = Self::pick(moves, &mut scores, i);
            let victim = b.captured(m);
            // Material this move wins. A new queen is worth 900 and costs the pawn, worth 100.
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

    /// Searches with iterative deepening and returns the best line, or `None` if the game is
    /// over.
    ///
    /// `report` is called after each completed iteration with the best line so far.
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

    /// Iterative deepening with aspiration windows, MultiPV and searchmoves.
    ///
    /// Returns the lines of the last completed iteration, best first, or nothing if there is no
    /// legal move to search. A limit can end the search before `max_depth`, and the result is
    /// also empty if that happens during the first iteration. On return the main thread sets
    /// the shared stop flag, so the other threads finish too.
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
        // The reported lines of the previous iteration, best first.
        let mut lines: Vec<SearchLine> = Vec::new();
        let mut prev_best = Move::NONE;
        let mut stability = 0u32;
        let mut prev_score = 0;
        for depth in 1..=max_depth.max(1) {
            // Helper threads skip every third depth, at an offset set by their index, so they
            // do not repeat the main thread's work.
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
                // A partly searched iteration is meant to count if its best move beat the
                // previous best. `results` is in search order here and that order starts with
                // the previous best move, so the first entry is normally the move already in
                // `lines`.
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
            // Search the best moves first next time. Any root moves without a result keep their
            // order at the end.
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
            // For `go mate n`, stop at the first mate that is short enough.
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
            // Time: stop early when the best move is stable, later when it changes or the score
            // drops. The factor scales the soft limit by 0.45 to 1.8. Each iteration with the
            // same best move takes off 0.1, up to 0.6, and a drop of a full pawn adds 0.5.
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

    /// One iteration with an aspiration window around the previous score.
    ///
    /// Consecutive iterations usually agree, and a narrow window causes more cutoffs. If the
    /// score falls outside, the window is widened on that side, doubling each time, and the
    /// search repeated. `results` is filled with the root moves of the last window tried.
    /// Returns whether the iteration finished.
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
        // Half-width of the window in centipawns.
        let mut delta = 20;
        let (mut alpha, mut beta) = match prev {
            // Shallow scores jump around too much, and mate scores move by whole plies.
            Some(s) if depth >= 4 && s.abs() < TB_WIN => (s - delta, s + delta),
            _ => (-INFINITY, INFINITY),
        };
        loop {
            results.clear();
            let (score, complete) = self.root_window(b, depth, root, alpha, beta, results);
            if !complete {
                return false;
            }
            // Fail low: every move is worse than expected. Pull beta in as well, since the true
            // score is known to be below the old alpha.
            if score <= alpha && alpha > -INFINITY {
                // Short searches skip these reports to keep the output readable.
                if opts.thread == 0 && self.control.elapsed() > Duration::from_secs(3) {
                    self.report_bound(depth, alpha, false, results, info);
                }
                beta = (alpha + beta) / 2;
                alpha = (score - delta).max(-INFINITY);
            } else if score >= beta && beta < INFINITY {
                // Fail high: a move is better than expected.
                if opts.thread == 0 && self.control.elapsed() > Duration::from_secs(3) {
                    self.report_bound(depth, beta, true, results, info);
                }
                beta = (score + delta).min(INFINITY);
            } else {
                return true;
            }
            delta += delta;
            // The window has grown past ten pawns, so stop guessing.
            if delta > 1_000 {
                alpha = -INFINITY;
                beta = INFINITY;
            }
        }
    }

    /// Reports a window that failed, with `lower` telling whether the score is a lower bound.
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
    ///
    /// The root has its own loop because it needs a line for every move, applies no pruning and
    /// never consults the table for a cutoff.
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
            // The child counts itself too, so root moves add one extra node each.
            self.count_node();
            b.make(m);
            let d = depth as i32 - 1;
            let mut score;
            // The same scheme as in `search`: a full window for the first move, then null
            // windows.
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
            // Moves that did not beat alpha carry an upper bound, which is only good for
            // sorting.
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
                        // Put the refuting move first in `results`, where a report finds it.
                        // `root` keeps its order, so the repeated search does not start with
                        // it.
                        let last = results.len() - 1;
                        results.swap(0, last);
                        return (score, true);
                    }
                }
            }
        }
        (best, true)
    }

    /// One iteration reporting the `k` best root moves with exact scores. Returns whether it
    /// finished.
    ///
    /// The first `k` moves need a full window. After that a move is searched exactly only if a
    /// null window shows that it beats the current k-th best.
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

    /// Exact score of one root move at a given depth, from the root side's point of view, with
    /// the line that follows. Used to compare a chosen move with alternatives. The result is
    /// meaningless if `stopped` is set afterwards.
    pub fn score_of(&mut self, b: &mut Board, m: Move, depth: u32) -> (i32, Vec<Move>) {
        // `depth` counts the move itself, hence the minus one below.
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
    // A narrow, exhaustive search used by the procedure. Because every attacking move must give
    // check, the defender has few replies and quite deep mates stay affordable.

    /// The shortest forced mate within `max_moves` moves in which every attacking move is a
    /// check.
    ///
    /// Returns the line with the longest defence, or `None` if there is no such mate or the
    /// search was stopped. A mate that needs a quiet move is not found.
    pub fn mate_by_checks(&mut self, b: &mut Board, max_moves: u32) -> Option<Vec<Move>> {
        // Trying one move, then two, and so on guarantees that the first mate found is the
        // shortest.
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

    /// The attacker's turn: finds one checking move that mates within `moves_left`.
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
            // Legal, and a check. The side to move is now the defender.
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

    /// The defender's turn: every reply must still lose. Returns the line that resists longest,
    /// or `None` as soon as one reply escapes.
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

/// Whether an ordering score marks a capture that does not lose material. It recovers the
/// exchange result already encoded by `score_moves` instead of computing it again.
#[inline(always)]
fn b_see_good(score: i32) -> bool {
    // The allowance covers negative capture history within the band.
    score >= 1_000_000_000 - 100_000
}

// MARK: Threads

/// Searches with `threads` threads sharing one transposition table (lazy SMP).
///
/// Every thread searches the same root independently. They help each other only through the
/// table, where one thread finds work another has done. Thread 0 reports and decides, and its
/// lines are returned.
///
/// `configure` is called on every searcher before it starts, for example to set callbacks.
///
/// # Panics
///
/// Panics if the operating system cannot start a thread, or if a search thread panics.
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
                // 16 MiB: each ply of recursion keeps a move list and several vectors on the
                // stack or heap, and a line can be MAX_PLY plies deep.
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
        // The scope joins the helpers, so they have to be told to stop first.
        control.stop.store(true, Ordering::Relaxed);
        lines
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::game::{Game, GameResult};

    /// Stalemate at the leaves scores 0 for every window, even with a misleading table entry.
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

    /// The table must return mates with their distance, tablebase results and evaluations
    /// unchanged, for both sides and at any ply.
    #[test]
    fn table_keeps_mate_and_tablebase_scores() {
        let table = TranspositionTable::new(1);
        let mut scores = vec![0, 1, 984, 20_000];
        for ply in [0, 1, 2, 7, MAX_PLY as i32] {
            scores.extend([MATE - ply, TB_WIN - ply]);
        }
        for score in scores.into_iter().flat_map(|s| [s, -s]) {
            // A mate can only be found below the node that stores it.
            let ply = if score.abs() > MATE - 7 { 0 } else { 7 };
            let entry = TtEntry {
                mv: Move::NONE,
                score: score_to_tt(score, ply),
                eval: 17,
                depth: 3,
                bound: EXACT,
            };
            table.store(1, entry);
            let found = table.probe(1).unwrap();
            assert_eq!(score_from_tt(found.score, ply), score);
            assert_eq!((found.eval, found.depth, found.bound), (17, 3, EXACT));
        }
        // From a node two plies further down, the same mate is two plies further from the root.
        let stored = score_to_tt(MATE - 9, 4);
        assert_eq!(score_from_tt(stored, 6), MATE - 11);
    }

    /// A search that ends in a table entry still reports the distance to mate.
    #[test]
    fn cached_mate_keeps_its_distance() {
        // 1...Kb8 is forced and 2.Qe8 mates, so seen from ply 1 the mate stands at ply 3.
        let mut b = Board::from_fen("k7/8/1K6/8/8/8/4Q3/8 b - - 1 1").unwrap();
        let mut s = Searcher::new(&Limits::depth(6));
        let expected = 3 - MATE;
        let mut pv = Vec::new();
        let score = s.search(&mut b, 4, -INFINITY, INFINITY, 1, &mut pv, false);
        assert_eq!(score, expected);
        // The table now answers a null window. The depth is lower because a position without a
        // table move is searched one ply less deeply.
        let nodes = s.nodes;
        assert_eq!(s.search(&mut b, 3, 0, 1, 1, &mut pv, false), expected);
        assert_eq!(s.nodes, nodes + 1);
    }

    /// Three near-identical positions: one legal escape, checkmate and a dead draw.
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

    /// Checkmate on the very ply that completes the fifty-move count is still checkmate.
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

    /// With legal moves left, a clock of 100 or more is a draw, whether or not in check.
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

    /// Ponder budgets run from the first hit, whether it comes before or after the limits are
    /// set.
    #[test]
    fn ponder_limits_count_only_time_since_first_hit() {
        let limits = Limits {
            max_depth: 64,
            time: None,
            nodes: Some(4096),
        };
        for early_hit in [false, true] {
            let mut c = SearchControl::with_ponder(&limits, true);
            // Pretend the search began ten seconds ago. None of that may count against the
            // budget.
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

    /// A stray `ponderhit` must not restart the clock of a normal search.
    #[test]
    fn ordinary_search_ignores_hits() {
        let c = SearchControl::new(&Limits::time(D::from_millis(100)));
        c.ponderhit();
        assert!(!c.is_pondering());
        assert!(!c.past_hard(c.start + D::from_millis(99)));
        assert!(c.past_hard(c.start + D::from_millis(100)));
    }
}
