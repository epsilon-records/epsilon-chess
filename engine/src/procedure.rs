//! The seven-step procedure from "A Systematic Procedure for Move Selection in Chess",
//! verified by look-ahead search, with an explanation for every step.

use std::time::{Duration, Instant};

use crate::board::Board;
use crate::rules::*;
use crate::search::{self, Limits, RootOptions, SearchLine, Searcher, MATE, MATE_THRESHOLD};
use crate::strength::{Skill, MAX_SKILL};
use crate::types::*;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Step {
    OpponentThreat = 1,
    Fork,
    Pin,
    Attack,
    Defense,
    LeastValuableUnit,
    Verification,
}

impl Step {
    pub const ALL: [Step; 7] = [
        Step::OpponentThreat,
        Step::Fork,
        Step::Pin,
        Step::Attack,
        Step::Defense,
        Step::LeastValuableUnit,
        Step::Verification,
    ];

    pub fn title(self) -> &'static str {
        match self {
            Step::OpponentThreat => "Opponent's threat",
            Step::Fork => "Fork",
            Step::Pin => "Pin and skewer",
            Step::Attack => "Attack",
            Step::Defense => "Defense",
            Step::LeastValuableUnit => "Least valuable unit",
            Step::Verification => "Verification",
        }
    }
}

/// Which part of the procedure produced the chosen move.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Source {
    Checkmate,
    Fork,
    Pin,
    Skewer,
    Attack,
    Defense,
    Quiet,
    DamageControl,
    Stalemate,
    Combination,
    Book,
}

impl Source {
    pub fn label(self) -> &'static str {
        match self {
            Source::Checkmate => "Attack: checkmate",
            Source::Fork => "Fork",
            Source::Pin => "Pin",
            Source::Skewer => "Skewer",
            Source::Attack => "Attack",
            Source::Defense => "Defense",
            Source::Quiet => "Quiet move",
            Source::DamageControl => "Damage control",
            Source::Stalemate => "Draw by stalemate",
            Source::Combination => "Combination",
            Source::Book => "Opening book",
        }
    }

    pub fn key(self) -> &'static str {
        match self {
            Source::Checkmate => "checkmate",
            Source::Fork => "fork",
            Source::Pin => "pin",
            Source::Skewer => "skewer",
            Source::Attack => "attack",
            Source::Defense => "defense",
            Source::Quiet => "quiet",
            Source::DamageControl => "damageControl",
            Source::Stalemate => "stalemate",
            Source::Combination => "combination",
            Source::Book => "book",
        }
    }

    pub fn step(self) -> Option<Step> {
        match self {
            Source::Checkmate | Source::Attack | Source::Combination => Some(Step::Attack),
            Source::Fork => Some(Step::Fork),
            Source::Pin | Source::Skewer => Some(Step::Pin),
            Source::Defense => Some(Step::Defense),
            _ => None,
        }
    }
}

#[derive(Clone, Debug)]
pub struct StepNote {
    pub step: Step,
    pub text: String,
    /// True for the step that decided the move.
    pub decisive: bool,
}

#[derive(Clone, Debug)]
pub struct Decision {
    pub mv: Move,
    pub san: String,
    pub source: Source,
    pub summary: String,
    pub notes: Vec<StepNote>,
    /// The line the search expects, in algebraic notation; empty when no search ran.
    pub line: String,
    /// The search's evaluation for the mover, such as "+1.4" or "mate in 3".
    pub evaluation: Option<String>,
}

/// Qualitative playing profiles. These are behavior presets, not calibrated Elo ratings.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
#[repr(u32)]
pub enum PlayingStyle {
    #[default]
    Balanced = 0,
    Tactical = 1,
    Positional = 2,
    BeginnerFriendly = 3,
}
impl PlayingStyle {
    pub const ALL: [PlayingStyle; 4] = [
        PlayingStyle::Balanced,
        PlayingStyle::Tactical,
        PlayingStyle::Positional,
        PlayingStyle::BeginnerFriendly,
    ];
    pub fn from_code(code: u32) -> Self {
        match code {
            1 => Self::Tactical,
            2 => Self::Positional,
            3 => Self::BeginnerFriendly,
            _ => Self::Balanced,
        }
    }
    pub fn search_multipv(self) -> usize {
        if self == Self::Balanced {
            1
        } else {
            4
        }
    }
    pub fn skill_level(self) -> u32 {
        if self == Self::BeginnerFriendly {
            7
        } else {
            MAX_SKILL
        }
    }
    fn skill(self) -> Skill {
        Skill {
            level: self.skill_level(),
        }
    }
    fn bias(self, c: &Candidate) -> i32 {
        match self {
            Self::Balanced | Self::BeginnerFriendly => 0,
            Self::Tactical => (c.capture_gain / 12
                + c.fork_gain / 12
                + c.attack_value() / 2
                + if c.gives_check { 12 } else { 0 })
            .clamp(0, 30),
            Self::Positional => (c.quiet / 8 + c.pin_value / 12 + c.skewer_gain / 12
                - c.loose_pieces * 4)
                .clamp(-25, 25),
        }
    }
    fn choose_line(self, lines: &[SearchLine], candidates: &[Candidate], seed: u64) -> usize {
        if lines.len() < 2 || self == Self::Balanced {
            return 0;
        }
        if self == Self::BeginnerFriendly {
            return self.skill().pick(lines, seed);
        }
        lines
            .iter()
            .enumerate()
            .max_by_key(|(_, line)| {
                let bias = candidates
                    .iter()
                    .find(|c| c.mv == line.mv)
                    .map(|c| self.bias(c))
                    .unwrap_or(0);
                line.score + bias
            })
            .map(|(index, _)| index)
            .unwrap_or(0)
    }
}
fn position_seed(board: &Board) -> u64 {
    board
        .to_fen()
        .bytes()
        .fold(0xcbf2_9ce4_8422_2325u64, |hash, byte| {
            (hash ^ byte as u64).wrapping_mul(0x0000_0100_0000_01B3)
        })
}

#[derive(Clone, Copy, Debug)]
pub struct ProcedureLimits {
    pub max_depth: u32,
    pub time: Option<Duration>,
    /// Optional deterministic node budget for the look-ahead search.
    pub node_limit: Option<u64>,
    pub mate_moves: u32,
    /// Play from the opening book while the position is in it.
    pub use_book: bool,
    pub style: PlayingStyle,
}

impl ProcedureLimits {
    /// For play: deepens until the time is used, up to 8 plies.
    pub fn play() -> Self {
        ProcedureLimits {
            max_depth: 8,
            time: Some(Duration::from_millis(1500)),
            node_limit: None,
            mate_moves: 3,
            use_book: true,
            style: PlayingStyle::Balanced,
        }
    }
    /// For tests and analysis: a fixed depth, so results do not depend on machine speed.
    pub fn fixed(depth: u32) -> Self {
        ProcedureLimits {
            max_depth: depth,
            time: None,
            node_limit: None,
            mate_moves: 3,
            use_book: false,
            style: PlayingStyle::Balanced,
        }
    }
    fn search_limits(&self, skill: Skill) -> Limits {
        let nodes = match (skill.max_nodes(), self.node_limit) {
            (Some(a), Some(b)) => Some(a.min(b)),
            (a, b) => a.or(b),
        };
        Limits {
            max_depth: self.max_depth.min(skill.max_depth()),
            time: self.time,
            nodes,
        }
    }
}

#[derive(Clone)]
struct Candidate {
    mv: Move,
    kind: usize,
    after: Board,
    capture_gain: i32,
    gives_check: bool,
    mates: bool,
    stalemates: bool,
    draw_value: i32,
    risk: i32,
    risk_reason: String,
    fork_gain: i32,
    fork_targets: Vec<usize>,
    pin_value: i32,
    pin_text: String,
    skewer_gain: i32,
    skewer_text: String,
    pile_on_gain: i32,
    pile_on_target: Option<usize>,
    threat_gain: i32,
    threat_target: Option<usize>,
    quiet: i32,
    loose_pieces: i32,
}

impl Candidate {
    fn net(&self) -> i32 {
        self.capture_gain - self.risk
    }
    fn line_value(&self) -> i32 {
        self.pin_value + self.skewer_gain + self.pile_on_gain
    }
    fn gains_tempo_through_attack(&self) -> bool {
        !self.gives_check && self.capture_gain <= 0 && self.threat_gain > 0 && self.quiet > 0
    }
    fn attack_value(&self) -> i32 {
        self.threat_gain / 4 + if self.gives_check { 10 } else { 0 }
    }
}

fn piece_text(b: &Board, s: usize) -> String {
    match b.piece_at(s) {
        Some((_, k)) => format!("{} on {}", PIECE_NAMES[k], square_name(s)),
        None => square_name(s),
    }
}

/// Formats centipawns as pawns, for example 300 → "3 pawns".
pub fn pawns(centipawns: i32) -> String {
    let value = centipawns as f64 / 100.0;
    let text = if value == value.round() {
        format!("{}", value as i64)
    } else {
        format!("{value:.1}")
    };
    if value == 1.0 {
        "1 pawn".into()
    } else {
        format!("{text} pawns")
    }
}

/// Formats a search score for the mover: "+1.4", "-0.3", "mate in 3" or "mated in 2".
pub fn format_evaluation(score: i32) -> String {
    if score >= MATE_THRESHOLD {
        return format!("mate in {}", (MATE - score + 1) / 2);
    }
    if score <= -MATE_THRESHOLD {
        return format!("mated in {}", (MATE + score + 1) / 2);
    }
    format!("{:+.1}", score as f64 / 100.0)
}

pub struct ProcedureEngine {
    pub limits: ProcedureLimits,
    strength: Option<Skill>,
}

impl ProcedureEngine {
    pub fn new(limits: ProcedureLimits) -> Self {
        ProcedureEngine {
            limits,
            strength: None,
        }
    }

    /// Use the same search caps and line selection as UCI_LimitStrength.
    pub fn with_elo(mut self, elo: u32) -> Self {
        self.strength = Some(Skill::from_elo(elo));
        self
    }

    // MARK: Candidate analysis

    fn analyse(&self, m: Move, p: &mut Board) -> Option<Candidate> {
        let (us, kind) = p.piece_at(m.from())?;
        let mut after = p.after(m);
        let mut c = Candidate {
            mv: m,
            kind,
            after: Board::start(),
            capture_gain: p.captured_piece(m).map(|(_, k)| VALUES[k]).unwrap_or(0)
                + m.promotion().map(|k| VALUES[k] - VALUES[PAWN]).unwrap_or(0),
            gives_check: after.in_check(),
            mates: false,
            stalemates: false,
            draw_value: 0,
            risk: 0,
            risk_reason: String::new(),
            fork_gain: 0,
            fork_targets: vec![],
            pin_value: 0,
            pin_text: String::new(),
            skewer_gain: 0,
            skewer_text: String::new(),
            pile_on_gain: 0,
            pile_on_target: None,
            threat_gain: 0,
            threat_target: None,
            quiet: 0,
            loose_pieces: 0,
        };
        let opponent_has_move = after.has_legal_move();
        c.mates = c.gives_check && !opponent_has_move;
        if c.mates {
            c.after = after;
            return Some(c);
        }
        c.stalemates = !c.gives_check && !opponent_has_move;
        if c.stalemates {
            // Scored as a draw, never as the material the move would otherwise win.
            c.draw_value = -material_balance(us, p);
            c.after = after;
            return Some(c);
        }

        let (risk, reason) = self.verify(&mut after, us, m.to());
        c.risk = risk;
        c.risk_reason = reason;
        c.loose_pieces = loose_pieces(us, &after);
        c.quiet = quiet_score(m, kind, us, p);

        // A piece the opponent can win earns nothing for what it attacks: they take it instead.
        if after.exposure(m.to()) != 0 {
            c.after = after;
            return Some(c);
        }

        let (fork_gain, fork_targets) = fork_gain(&after, m.to(), us);
        c.fork_gain = fork_gain;
        c.fork_targets = fork_targets;

        let (pin, pin_text, skewer, skewer_text) = line_motifs(&after, m.to(), us);
        c.pin_value = pin;
        c.pin_text = pin_text;
        c.skewer_gain = skewer;
        c.skewer_text = skewer_text;

        let reach = after.attacked_from(m.to());
        let moved_value = after.piece_at(m.to()).map(|(_, k)| VALUES[k]).unwrap_or(0);
        for pinned in pinned_pieces(&after, us) {
            if reach & bit(pinned) == 0 {
                continue;
            }
            let v = after.piece_at(pinned).map(|(_, k)| VALUES[k]).unwrap_or(0);
            if moved_value < v && v - moved_value > c.pile_on_gain {
                c.pile_on_gain = v - moved_value;
                c.pile_on_target = Some(pinned);
            }
        }

        for t in squares(reach) {
            let Some((vc, vk)) = after.piece_at(t) else {
                continue;
            };
            if vc == us || vk == KING {
                continue;
            }
            let g = after.exchange_gain(t, us).max(0);
            if g > c.threat_gain {
                c.threat_gain = g;
                c.threat_target = Some(t);
            }
        }
        c.after = after;
        Some(c)
    }

    /// Step 7, one move deep: the worst material loss `us` faces after the opponent's best reply.
    /// A piece the move itself places en prise counts on top of anything already hanging.
    fn verify(&self, after: &mut Board, us: usize, moved: usize) -> (i32, String) {
        let mut worst = 0;
        let mut reason = String::new();
        for s in squares(after.by_color[us]) {
            if s == moved {
                continue;
            }
            let Some((_, kind)) = after.piece_at(s) else {
                continue;
            };
            if kind == KING {
                continue;
            }
            let loss = after.exposure(s);
            if loss > worst {
                worst = loss;
                reason = format!(
                    "the {} on {} can be won (about {})",
                    PIECE_NAMES[kind],
                    square_name(s),
                    pawns(loss)
                );
            }
        }
        if let Some((color, kind)) = after.piece_at(moved) {
            if color == us {
                let loss = after.exposure(moved);
                if loss > 0 {
                    let own = format!(
                        "the {} moved to {} can be won (about {})",
                        PIECE_NAMES[kind],
                        square_name(moved),
                        pawns(loss)
                    );
                    reason = if worst > 0 {
                        format!("{reason}, and {own}")
                    } else {
                        own
                    };
                    worst += loss;
                }
            }
        }
        for reply in after.legal_moves() {
            let mut next = after.after(reply);
            if next.in_check() && !next.has_legal_move() {
                return (
                    100_000,
                    format!("it allows checkmate with {}", after.san(reply)),
                );
            }
            if let Some((vc, vk)) = after.captured_piece(reply) {
                if vc == us {
                    let promotion = reply
                        .promotion()
                        .map(|k| VALUES[k] - VALUES[PAWN])
                        .unwrap_or(0);
                    let loss = VALUES[vk] + promotion - next.exchange_gain(reply.to(), us).max(0);
                    if loss > worst {
                        worst = loss;
                        reason =
                            format!("{} wins material (about {})", after.san(reply), pawns(loss));
                    }
                }
            }
            let (fork, _) = fork_gain(&next, reply.to(), 1 - us);
            if fork > worst {
                worst = fork;
                reason = format!(
                    "it allows a fork with {} (about {})",
                    after.san(reply),
                    pawns(fork)
                );
            }
        }
        (worst, reason)
    }

    fn score(c: &Candidate) -> i32 {
        if c.mates {
            return 1_000_000;
        }
        if c.stalemates {
            return c.draw_value;
        }
        let motif = c.fork_gain.max(c.line_value()).max(c.attack_value());
        let unit = ((1000 - exchange_value(c.kind)) / 50).max(0);
        let tempo = if c.gains_tempo_through_attack() {
            10
        } else {
            0
        };
        c.net() + motif + c.quiet / 2 + tempo + unit - 15 * c.loose_pieces
    }

    fn source(c: &Candidate, current_threat: i32) -> Source {
        if c.mates {
            return Source::Checkmate;
        }
        if c.stalemates {
            return Source::Stalemate;
        }
        if c.net() >= 0 {
            if c.fork_gain > 0 {
                return Source::Fork;
            }
            if c.skewer_gain > 0 && c.skewer_gain >= c.pin_value + c.pile_on_gain {
                return Source::Skewer;
            }
            if c.line_value() > 0 {
                return Source::Pin;
            }
            if c.gives_check || c.capture_gain > 0 || c.threat_gain > 0 {
                return Source::Attack;
            }
        }
        if current_threat > 0 && c.risk < current_threat {
            return Source::Defense;
        }
        if c.net() < 0 {
            Source::DamageControl
        } else {
            Source::Quiet
        }
    }

    /// Step 7's one-move risk for a move: the material the opponent's best reply wins (for tests).
    pub fn risk_of(&self, board: &Board, m: Move) -> Option<i32> {
        let mut b = board.clone();
        self.analyse(m, &mut b).map(|c| c.risk)
    }

    // MARK: Draw offers

    /// Whether the engine, playing `color`, accepts a draw offered in this position: when it
    /// stands half a pawn or more worse, or when level (within a quarter pawn) after move 30.
    pub fn accepts_draw(&self, board: &Board, color: usize, depth: u32) -> bool {
        let mut b = board.clone();
        if !b.has_legal_move() {
            return false;
        }
        let mut s = Searcher::new(&Limits {
            max_depth: depth.min(self.limits.max_depth),
            time: self.limits.time,
            nodes: None,
        });
        let Some(line) = s.best_line(&mut b, depth.min(self.limits.max_depth), |_| {}) else {
            return false;
        };
        let ours = if b.side == color {
            line.score
        } else {
            -line.score
        };
        ours <= -50 || (ours.abs() <= 25 && b.fullmove > 30)
    }

    // MARK: Decision

    /// Runs the procedure for the side to move. None when there is no legal move.
    pub fn decide(&self, board: &Board) -> Option<Decision> {
        let start = Instant::now();
        let remaining = || {
            self.limits
                .time
                .map(|limit| limit.saturating_sub(start.elapsed()))
        };
        let mut p = board.clone();
        let us = p.side;
        let moves = p.legal_moves();
        if moves.is_empty() {
            return None;
        }

        // Step 1: what does the opponent threaten?
        let threats = p.threats_against(us);
        let current_threat = threats.first().map(|t| t.1).unwrap_or(0);

        let candidates: Vec<Candidate> = moves
            .iter()
            .filter_map(|&m| self.analyse(m, &mut p))
            .collect();
        let mut best_i = 0;
        let mut best_score = i32::MIN;
        for (i, c) in candidates.iter().enumerate() {
            let s = Self::score(c);
            if s > best_score {
                best_score = s;
                best_i = i;
            }
        }
        let find = |m: Move| candidates.iter().position(|c| c.mv == m);

        // Step 7, deepened: the search plays. A checks-only search looks for forced mates, then
        // an alpha-beta search picks the move. When it disagrees with the procedure, the
        // procedure's choice is scored at the same depth so the explanation can compare them.
        let procedure_i = best_i;
        // The opening book comes first: a book move needs no search.
        let mut book_i: Option<usize> = None;
        if self.limits.use_book {
            if let Some(m) = crate::book::book_move(&mut p.clone(), 0) {
                book_i = find(m);
            }
        }
        if let Some(i) = book_i {
            best_i = i;
        }
        let mut search_source: Option<Source> = None;
        let mut line_moves: Vec<Move> = vec![];
        let mut evaluation: Option<i32> = None;
        let mut searched_depth = 0;
        let mut searched_nodes = 0u64;
        // (procedure's move score, search's move score) when the search overruled the procedure.
        let mut overruled: Option<(i32, i32)> = None;
        if book_i.is_none() && !candidates[best_i].mates {
            // The optional explanation must fit within the same decision budget.
            let verify = |board: &mut Board, depth| {
                let time = remaining();
                if time.is_some_and(|t| t.as_millis() == 0) {
                    return (None, 0);
                }
                let mut verifier = Searcher::new(&Limits {
                    time,
                    nodes: self.limits.node_limit,
                    ..Limits::depth(depth)
                });
                let (score, _) = verifier.score_of(board, candidates[procedure_i].mv, depth);
                let completed = !verifier.stopped && !remaining().is_some_and(|t| t.is_zero());
                (completed.then_some(score), verifier.nodes)
            };
            let search_limits = Limits {
                time: remaining(),
                ..self
                    .limits
                    .search_limits(self.strength.unwrap_or_else(|| self.limits.style.skill()))
            };
            let mut searcher = Searcher::new(&search_limits);
            let mut sb = p.clone();
            if let Some(mate) = searcher
                .mate_by_checks(&mut sb, self.limits.mate_moves)
                .filter(|l| !l.is_empty())
            {
                if let Some(i) = find(mate[0]) {
                    let mate_score = MATE - mate.len() as i32;
                    if mate[0] != candidates[procedure_i].mv {
                        let depth = mate.len() as u32;
                        let (score, nodes) = verify(&mut sb, depth);
                        searched_nodes += nodes;
                        overruled = score.map(|value| (value, mate_score));
                    }
                    best_i = i;
                    search_source = Some(Source::Checkmate);
                    evaluation = Some(mate_score);
                    line_moves = mate;
                }
            } else {
                let options = RootOptions {
                    multipv: self
                        .strength
                        .map_or_else(|| self.limits.style.search_multipv(), Skill::multipv),
                    ..RootOptions::default()
                };
                let lines =
                    searcher.search_root(&mut sb, search_limits.max_depth, &options, &mut |_| {});
                let seed = position_seed(&p);
                let root_index = match self.strength {
                    Some(skill) => skill.pick(&lines, seed),
                    None => self.limits.style.choose_line(&lines, &candidates, seed),
                };
                if let Some(root) = lines.get(root_index) {
                    searched_depth = root.depth;
                    searched_nodes = root.nodes;
                    line_moves = root.pv.clone();
                    evaluation = Some(root.score);
                    let root_mates = root.score >= MATE_THRESHOLD;
                    if root_mates {
                        search_source = Some(Source::Checkmate);
                    }
                    if root.mv != candidates[procedure_i].mv {
                        if let Some(i) = find(root.mv) {
                            best_i = i;
                            let (score, nodes) = verify(&mut sb, root.depth);
                            searched_nodes += nodes;
                            if let Some(procedure_score) = score {
                                overruled = Some((procedure_score, root.score));
                                if !root_mates && root.score > procedure_score + 60 {
                                    search_source = Some(Source::Combination);
                                }
                            }
                        }
                    }
                }
            }
        }
        let best = &candidates[best_i];
        let chosen = if book_i.is_some() {
            Source::Book
        } else {
            search_source.unwrap_or_else(|| Self::source(best, current_threat))
        };
        let decisive = chosen.step();
        let line_text = p.san_line(&line_moves);
        let evaluation_text = evaluation.map(format_evaluation);

        let san_of = |m: Move| p.clone().san(m);
        let top = |list: Vec<&Candidate>, key: &dyn Fn(&Candidate) -> i32| -> Option<Candidate> {
            let mut best: Option<&Candidate> = None;
            for c in list {
                if best.is_none_or(|b| key(c) > key(b)) {
                    best = Some(c);
                }
            }
            best.cloned()
        };
        let safe: Vec<&Candidate> = candidates
            .iter()
            .filter(|c| c.net() >= 0 && !c.stalemates)
            .collect();
        let mut notes: Vec<StepNote> = vec![];
        let mut note = |step: Step, text: String| {
            notes.push(StepNote {
                step,
                text,
                decisive: Some(step) == decisive,
            })
        };
        let us_name = COLOR_NAMES[us];

        // 1. Opponent's threat
        if p.in_check() {
            let names: Vec<String> = p
                .attackers(p.king_square(us), 1 - us)
                .into_iter()
                .map(|s| piece_text(&p, s))
                .collect();
            note(
                Step::OpponentThreat,
                format!("{us_name} is in check from the {}.", names.join(" and ")),
            );
        } else if threats.is_empty() {
            note(
                Step::OpponentThreat,
                format!("No immediate threat: no {us_name} piece can be won by exchange."),
            );
        } else {
            let list: Vec<String> = threats
                .iter()
                .take(3)
                .map(|&(s, loss)| format!("the {} (about {})", piece_text(&p, s), pawns(loss)))
                .collect();
            note(
                Step::OpponentThreat,
                format!("Under threat: {}.", list.join(", ")),
            );
        }

        // 2. Fork: when the fork decided the move, describe the move played.
        let fork_note = if decisive == Some(Step::Fork) {
            Some(best.clone())
        } else {
            top(
                safe.iter().copied().filter(|c| c.fork_gain > 0).collect(),
                &|c| c.fork_gain + c.net(),
            )
        };
        if let Some(f) = fork_note {
            let names: Vec<String> = f
                .fork_targets
                .iter()
                .map(|&s| piece_text(&f.after, s))
                .collect();
            note(
                Step::Fork,
                format!(
                    "{} attacks the {}, winning about {}.",
                    san_of(f.mv),
                    names.join(" and "),
                    pawns(f.fork_gain)
                ),
            );
        } else {
            note(Step::Fork, "No safe fork available.".into());
        }

        // 3. Pin and skewer
        if let Some(l) = top(
            safe.iter()
                .copied()
                .filter(|c| c.line_value() > 0)
                .collect(),
            &|c| c.line_value() + c.net(),
        ) {
            let text = if l.skewer_gain > 0 && l.skewer_gain >= l.pin_value + l.pile_on_gain {
                format!(
                    "{} {}, winning about {}.",
                    san_of(l.mv),
                    l.skewer_text,
                    pawns(l.skewer_gain)
                )
            } else if let (true, Some(t)) = (l.pile_on_gain > 0, l.pile_on_target) {
                let name = l
                    .after
                    .piece_at(t)
                    .map(|(_, k)| PIECE_NAMES[k])
                    .unwrap_or("piece");
                format!(
                    "{} attacks the pinned {} on {} again.",
                    san_of(l.mv),
                    name,
                    square_name(t)
                )
            } else {
                format!("{} {}.", san_of(l.mv), l.pin_text)
            };
            note(Step::Pin, text);
        } else {
            note(Step::Pin, "No safe pin or skewer available.".into());
        }

        // 4. Attack: checks, captures, threats
        let attacks: Vec<&Candidate> = safe
            .iter()
            .copied()
            .filter(|c| c.gives_check || c.capture_gain > 0 || c.threat_gain > 0 || c.mates)
            .collect();
        if search_source.is_some() {
            note(
                Step::Attack,
                format!(
                    "{} leads by force to: {} ({}).",
                    san_of(best.mv),
                    line_text,
                    evaluation_text.clone().unwrap_or_default()
                ),
            );
        } else if let Some(a) = top(attacks, &Self::score) {
            let mut parts: Vec<String> = vec![];
            if a.mates {
                parts.push("checkmate".into());
            } else if a.gives_check {
                parts.push("check".into());
            }
            if let Some(k) = a.mv.promotion() {
                parts.push(format!(
                    "promotes to a {} (about {} gained)",
                    PIECE_NAMES[k],
                    pawns(VALUES[k] - VALUES[PAWN])
                ));
            }
            if a.capture_gain > 0 {
                if let Some((_, vk)) = p.captured_piece(a.mv) {
                    parts.push(format!(
                        "captures the {}, net about {}",
                        PIECE_NAMES[vk],
                        pawns(a.net())
                    ));
                }
            }
            if let (true, Some(t)) = (a.threat_gain > 0, a.threat_target) {
                if let Some((_, vk)) = a.after.piece_at(t) {
                    parts.push(format!(
                        "threatens the {} on {}",
                        PIECE_NAMES[vk],
                        square_name(t)
                    ));
                }
            }
            note(
                Step::Attack,
                format!("{}: {}.", san_of(a.mv), parts.join("; ")),
            );
        } else {
            note(Step::Attack, "No safe check, capture or threat.".into());
        }

        // 5. Defense
        let in_check = p.in_check();
        if current_threat == 0 && !in_check {
            note(Step::Defense, "Nothing to defend.".into());
        } else if let Some(d) = top(
            candidates
                .iter()
                .filter(|c| !c.stalemates && (c.risk < current_threat.max(1) || in_check))
                .collect(),
            &Self::score,
        ) {
            note(
                Step::Defense,
                format!("{} {}.", san_of(d.mv), defense_kind(&d, &threats, &p)),
            );
        } else if let Some(&(threatened, _)) = threats.first() {
            let escape = top(
                candidates
                    .iter()
                    .filter(|c| c.mv.from() == threatened)
                    .collect(),
                &Self::score,
            );
            match (p.piece_at(threatened), escape) {
                (Some((_, k)), Some(e)) if !e.risk_reason.is_empty() => note(
                    Step::Defense,
                    format!(
                        "No move saves all the material. Moving the {} from {} fails: after {}, {}.",
                        PIECE_NAMES[k],
                        square_name(threatened),
                        san_of(e.mv),
                        e.risk_reason
                    ),
                ),
                _ => note(Step::Defense, "No move saves all the material; limiting the loss.".into()),
            }
        } else {
            note(
                Step::Defense,
                "No move saves all the material; limiting the loss.".into(),
            );
        }

        // 6. Least valuable unit
        let same_job = candidates.iter().find(|c| {
            c.mv.to() == best.mv.to()
                && c.mv.from() != best.mv.from()
                && exchange_value(c.kind) > exchange_value(best.kind)
        });
        if let Some(alt) = same_job {
            note(
                Step::LeastValuableUnit,
                format!(
                    "Played with the {}, not the {}, which could reach {} too.",
                    PIECE_NAMES[best.kind],
                    PIECE_NAMES[alt.kind],
                    square_name(best.mv.to())
                ),
            );
        } else {
            note(
                Step::LeastValuableUnit,
                format!(
                    "Executed with the {}. Order of preference: pawn, pieces, queen.",
                    PIECE_NAMES[best.kind]
                ),
            );
        }

        // 7. Verification
        let best_san = san_of(best.mv);
        let opening = book_i
            .and_then(|_| crate::book::opening_name(&best.after.clone().repetition_key()))
            .or_else(|| crate::book::opening_name(&p.clone().repetition_key()));
        if book_i.is_some() {
            let name = opening
                .map(|(eco, n)| format!(" ({eco} {n})"))
                .unwrap_or_default();
            note(Step::Verification, format!("{best_san} is a book move{name}: sound opening theory, so no search was needed."));
        } else if best.mates {
            note(
                Step::Verification,
                format!("{best_san} is checkmate; no reply exists."),
            );
        } else if search_source == Some(Source::Checkmate) {
            note(
                Step::Verification,
                format!("Forced mate found by search: {line_text}."),
            );
        } else if searched_depth > 0 {
            let one_move = if best.risk == 0 {
                "the opponent cannot win material, fork or mate in one".to_string()
            } else {
                format!("the worst case one move ahead is that {}", best.risk_reason)
            };
            note(
                Step::Verification,
                format!(
                    "After {best_san}, {one_move}. Searched {searched_depth} plies ({searched_nodes} positions); expected line {line_text}, evaluation {}.",
                    evaluation_text.clone().unwrap_or_else(|| "0.0".into())
                ),
            );
        } else if best.risk == 0 {
            note(
                Step::Verification,
                format!("After {best_san}, the opponent cannot win material, fork or mate in one."),
            );
        } else {
            note(
                Step::Verification,
                format!(
                    "After {best_san}, the worst case is that {}.",
                    best.risk_reason
                ),
            );
        }

        if let Some((procedure_score, search_score)) = overruled {
            let first = san_of(candidates[procedure_i].mv);
            if let Some(v) = notes.iter_mut().find(|n| n.step == Step::Verification) {
                v.text.push_str(&format!(
                    " The procedure's first choice was {first} ({}); the search prefers {best_san} ({}).",
                    format_evaluation(procedure_score),
                    format_evaluation(search_score)
                ));
            }
        }

        if chosen != Source::Book && !best.mates && !best.stalemates {
            if let Some(v) = notes.iter_mut().find(|n| n.step == Step::Verification) {
                if best.gives_check {
                    v.text.push_str(" This is a check.");
                }
                if chosen != Source::Checkmate && best.gives_check {
                    v.text.push_str(" This gains a tempo through check.");
                } else if chosen != Source::Checkmate && best.gains_tempo_through_attack() {
                    v.text.push_str(" This gains a tempo through attack.");
                } else if chosen == Source::Quiet {
                    v.text.push_str(" This is a quiet move.");
                }
            }
        }

        let mut summary = summary_text(best, chosen, &best_san);
        if book_i.is_some() {
            summary = match opening {
                Some((eco, name)) => format!("{best_san}: opening book, {name} ({eco})."),
                None => format!("{best_san}: a move from the opening book."),
            };
        }
        if search_source == Some(Source::Checkmate) && line_moves.len() > 1 {
            if let Some(e) = &evaluation_text {
                summary = format!("{best_san} forces {e}: {line_text}.");
            }
        } else if search_source == Some(Source::Combination) {
            summary = format!(
                "{best_san} wins by force ({}): {line_text}.",
                evaluation_text.clone().unwrap_or_default()
            );
        }
        Some(Decision {
            mv: best.mv,
            san: best_san,
            source: chosen,
            summary,
            notes,
            line: line_text,
            evaluation: evaluation_text,
        })
    }
}

fn defense_kind(c: &Candidate, threats: &[(usize, i32)], p: &Board) -> String {
    let us = p.side;
    let threatened = threats
        .first()
        .map(|t| t.0)
        .unwrap_or_else(|| p.king_square(us));
    let before = p.attackers_bb(threatened, 1 - us);
    if c.gives_check || c.threat_gain > threats.first().map(|t| t.1).unwrap_or(0) {
        return "counters with a bigger threat".into();
    }
    if before & bit(c.mv.to()) != 0 && p.captured_piece(c.mv).is_some() {
        return "captures the attacker".into();
    }
    if c.mv.from() == threatened {
        return format!("moves the threatened {} to safety", PIECE_NAMES[c.kind]);
    }
    if c.after.attackers_bb(threatened, 1 - us).count_ones() < before.count_ones() {
        return "interposes on the line of attack".into();
    }
    let name = p
        .piece_at(threatened)
        .map(|(_, k)| PIECE_NAMES[k])
        .unwrap_or("piece");
    format!("defends the {name} on {}", square_name(threatened))
}

fn summary_text(c: &Candidate, source: Source, san: &str) -> String {
    match source {
        Source::Checkmate => format!("{san} is checkmate."),
        Source::Fork => format!(
            "{san} forks two targets and should win about {}.",
            pawns(c.fork_gain)
        ),
        Source::Pin => {
            if c.pile_on_gain > 0 {
                format!("{san} piles on a pinned piece.")
            } else {
                format!("{san} {}.", c.pin_text)
            }
        }
        Source::Skewer => format!("{san} {}.", c.skewer_text),
        Source::Attack => {
            if c.capture_gain > 0 {
                format!("{san} wins material: net about {}.", pawns(c.net()))
            } else if c.gives_check {
                format!("{san} gives a safe check.")
            } else {
                format!("{san} creates a threat.")
            }
        }
        Source::Defense => format!("{san} meets the opponent's threat."),
        Source::Quiet => format!("No tactic found; {san} improves the position safely."),
        Source::DamageControl => format!("Every move loses something; {san} loses the least."),
        Source::Stalemate => format!("{san} stalemates the opponent: the game is drawn."),
        Source::Combination => format!("{san} starts a combination found by search."),
        Source::Book => format!("{san} is a move from the opening book."),
    }
}

/// Material the piece on `forker` wins by attacking two targets at once; the victim is to move.
fn fork_gain(pos: &Board, forker: usize, attacker: usize) -> (i32, Vec<usize>) {
    let Some((color, kind)) = pos.piece_at(forker) else {
        return (0, vec![]);
    };
    if color != attacker {
        return (0, vec![]);
    }
    let mut gains: Vec<i32> = vec![];
    let mut targets: Vec<usize> = vec![];
    let mut hits_king = false;
    for t in squares(pos.attacked_from(forker)) {
        let Some((vc, vk)) = pos.piece_at(t) else {
            continue;
        };
        if vc == attacker {
            continue;
        }
        if vk == KING {
            hits_king = true;
            targets.push(t);
            continue;
        }
        let defended = pos.attackers_bb(t, vc) != 0;
        let g = if defended {
            (VALUES[vk] - VALUES[kind]).max(0)
        } else {
            VALUES[vk]
        };
        if g > 0 {
            gains.push(g);
            targets.push(t);
        }
    }
    if targets.len() < 2 {
        return (0, vec![]);
    }
    gains.sort_by(|a, b| b.cmp(a));
    // The opponent saves the most valuable target; a check leaves the other one hanging.
    let gain = if hits_king {
        gains.first().copied().unwrap_or(0)
    } else {
        gains.get(1).copied().unwrap_or(0)
    };
    // A fork only works if the forking piece cannot simply be taken.
    if pos.exposure(forker) > 0 {
        return (0, vec![]);
    }
    (gain, if gain > 0 { targets } else { vec![] })
}

/// Pins and skewers created by the slider on `s`.
fn line_motifs(pos: &Board, s: usize, us: usize) -> (i32, String, i32, String) {
    let Some((color, kind)) = pos.piece_at(s) else {
        return (0, String::new(), 0, String::new());
    };
    if color != us {
        return (0, String::new(), 0, String::new());
    }
    let (mut pin, mut skewer) = (0, 0);
    let (mut pin_text, mut skewer_text) = (String::new(), String::new());
    for &(df, dr) in sliding_dirs(kind) {
        let Some(first) = pos.first_piece(s, df, dr) else {
            continue;
        };
        let Some((fc, fk)) = pos.piece_at(first) else {
            continue;
        };
        if fc == us {
            continue;
        }
        let Some(second) = pos.first_piece(first, df, dr) else {
            continue;
        };
        let Some((bc, bk)) = pos.piece_at(second) else {
            continue;
        };
        if bc == us {
            continue;
        }
        if fk != KING && fk != PAWN && (bk == KING || VALUES[bk] > VALUES[fk]) {
            let value = if bk == KING { 40 } else { 30 };
            if value > pin {
                pin = value;
                let kind_text = if bk == KING { "absolute" } else { "relative" };
                pin_text = format!(
                    "pins the {} on {} to the {} on {} ({kind_text} pin)",
                    PIECE_NAMES[fk],
                    square_name(first),
                    PIECE_NAMES[bk],
                    square_name(second)
                );
            }
        } else if bk != KING && (fk == KING || VALUES[fk] > VALUES[kind]) {
            let defended = pos.attackers_bb(second, bc) != 0;
            let g = if defended {
                (VALUES[bk] - VALUES[kind]).max(0)
            } else {
                VALUES[bk]
            };
            if g > skewer {
                skewer = g;
                skewer_text = format!(
                    "skewers the {} on {} and the {} on {}",
                    PIECE_NAMES[fk],
                    square_name(first),
                    PIECE_NAMES[bk],
                    square_name(second)
                );
            }
        }
    }
    (pin, pin_text, skewer, skewer_text)
}

/// Enemy pieces currently pinned by `us`'s sliders.
fn pinned_pieces(pos: &Board, us: usize) -> Vec<usize> {
    let mut out = vec![];
    for s in squares(pos.by_color[us]) {
        let (_, kind) = pos.piece_at(s).unwrap();
        for &(df, dr) in sliding_dirs(kind) {
            let Some(first) = pos.first_piece(s, df, dr) else {
                continue;
            };
            let Some((fc, fk)) = pos.piece_at(first) else {
                continue;
            };
            if fc == us || fk == KING {
                continue;
            }
            let Some(second) = pos.first_piece(first, df, dr) else {
                continue;
            };
            let Some((bc, bk)) = pos.piece_at(second) else {
                continue;
            };
            if bc != us && (bk == KING || VALUES[bk] > VALUES[fk]) {
                out.push(first);
            }
        }
    }
    out
}

/// Positional tie-breaks for quiet moves: development, centre, castling, keeping the queen back.
fn quiet_score(m: Move, kind: usize, us: usize, p: &Board) -> i32 {
    let mut non_pawn = 0;
    for c in 0..2 {
        for k in KNIGHT..=QUEEN {
            non_pawn += p.pieces[c * 6 + k].count_ones() as i32 * VALUES[k];
        }
    }
    let endgame = non_pawn <= 2600;
    let to_file = (m.to() & 7) as i32;
    let to_rank = (m.to() >> 3) as i32;
    let centre_distance = (2 * to_file - 7).abs().max((2 * to_rank - 7).abs());
    let home_rank = if us == WHITE { 0 } else { 7 };
    let fullmove = p.fullmove as i32;
    match kind {
        PAWN => {
            if endgame {
                5 * if us == WHITE { to_rank } else { 7 - to_rank }
            } else if to_file == 3 || to_file == 4 {
                15
            } else if to_file == 0 || to_file == 7 {
                -10
            } else if to_file == 5 || to_file == 6 {
                -5
            } else {
                0
            }
        }
        KNIGHT | BISHOP => {
            let mut s = 0;
            if (m.from() >> 3) as i32 == home_rank {
                s += 25;
            }
            if to_rank == home_rank {
                s -= 20;
            }
            s + (7 - centre_distance) * 3
        }
        ROOK => {
            if !endgame && fullmove < 12 {
                -10
            } else {
                0
            }
        }
        QUEEN => {
            if fullmove < 10 {
                -30
            } else {
                0
            }
        }
        _ => {
            if m.is_castle() {
                60
            } else if endgame {
                (7 - centre_distance) * 4
            } else {
                -40
            }
        }
    }
}

fn material_balance(us: usize, p: &Board) -> i32 {
    let mut total = 0;
    for k in PAWN..KING {
        total += (p.pieces[us * 6 + k].count_ones() as i32
            - p.pieces[(1 - us) * 6 + k].count_ones() as i32)
            * VALUES[k];
    }
    total
}

/// Our knights, bishops, rooks and queens that nothing defends.
fn loose_pieces(us: usize, pos: &Board) -> i32 {
    let mut n = 0;
    for k in KNIGHT..=QUEEN {
        for s in squares(pos.pieces[us * 6 + k]) {
            if pos.attackers_bb(s, us) == 0 {
                n += 1;
            }
        }
    }
    n
}

/// The draw-offer search depth used by the app.
pub const DRAW_OFFER_DEPTH: u32 = 5;

/// For callers that want the search's own mate distance.
pub fn mate_in(score: i32) -> Option<i32> {
    search::mate_in(score)
}
