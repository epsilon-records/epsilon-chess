//! Response bodies of the v1 contract.
//!
//! These types mirror the schemas in `api/openapi.json`, and `tests/contract.rs` checks every
//! field in both directions. Unknown response fields are ignored, so a newer server can add
//! some. An unknown enum value, on the other hand, is a decoding error.
//!
//! Squares are numbered 0 (a1), 1 (b1) to 63 (h8). Scores are in centipawns, hundredths of a
//! pawn.

use serde::{Deserialize, Serialize};

/// Defines a response object: camel-case JSON names, public fields and the usual derives.
/// `#[non_exhaustive]` keeps later additions compatible.
macro_rules! model {
    ($(#[$doc:meta])* $name:ident { $($(#[$field_doc:meta])* $field:ident: $type:ty,)* }) => {
        $(#[$doc])*
        #[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
        #[serde(rename_all = "camelCase")]
        #[non_exhaustive]
        pub struct $name {
            $($(#[$field_doc])* pub $field: $type,)*
        }
    };
}

/// Defines an enum of plain JSON strings in camel case.
macro_rules! choices {
    ($(#[$doc:meta])* $name:ident { $($(#[$variant_doc:meta])* $variant:ident,)* }) => {
        $(#[$doc])*
        #[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
        #[serde(rename_all = "camelCase")]
        #[non_exhaustive]
        pub enum $name {
            $($(#[$variant_doc])* $variant,)*
        }
    };
}

choices! {
    /// Side to move, winner or piece colour.
    Color {
        /// White.
        White,
        /// Black.
        Black,
    }
}

choices! {
    /// Chess piece type.
    PieceKind {
        /// Pawn.
        Pawn,
        /// Knight.
        Knight,
        /// Bishop.
        Bishop,
        /// Rook.
        Rook,
        /// Queen.
        Queen,
        /// King.
        King,
    }
}

choices! {
    /// How a game ended.
    ResultKind {
        /// Checkmate.
        Checkmate,
        /// Stalemate.
        Stalemate,
        /// Claimed fifty-move draw.
        FiftyMoveRule,
        /// Claimed threefold repetition.
        ThreefoldRepetition,
        /// Automatic fivefold repetition.
        FivefoldRepetition,
        /// Automatic seventy-five-move draw.
        SeventyFiveMoveRule,
        /// Neither side can mate.
        InsufficientMaterial,
        /// Resignation.
        Resignation,
        /// Resignation when the opponent cannot mate.
        ResignationWithInsufficientMaterial,
        /// Agreed draw.
        DrawAgreed,
        /// Loss on time.
        TimeForfeit,
        /// Time ran out when the opponent cannot mate.
        TimeoutWithInsufficientMaterial,
        /// Result recorded without a derived reason.
        Recorded,
    }
}

choices! {
    /// Rule or tactic behind an engine decision.
    DecisionSource {
        /// Checkmate.
        Checkmate,
        /// Fork.
        Fork,
        /// Pin.
        Pin,
        /// Skewer.
        Skewer,
        /// Attack.
        Attack,
        /// Defense.
        Defense,
        /// Quiet move.
        Quiet,
        /// Damage control.
        DamageControl,
        /// Stalemate.
        Stalemate,
        /// Combination.
        Combination,
        /// Opening book.
        Book,
    }
}

/// PGN result token.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[non_exhaustive]
pub enum PgnResult {
    /// `1-0`
    #[serde(rename = "1-0")]
    WhiteWins,
    /// `0-1`
    #[serde(rename = "0-1")]
    BlackWins,
    /// `1/2-1/2`
    #[serde(rename = "1/2-1/2")]
    Draw,
    /// `*`
    #[serde(rename = "*")]
    Unfinished,
}

model! {
    /// Liveness and version information.
    HealthResponse {
        /// Always `ok`.
        status: String,
        /// Always `epsilon-api`.
        service: String,
        /// Server package version.
        version: String,
        /// Always `v1`.
        api_version: String,
    }
}

model! {
    /// A legal move. Squares are numbered 0 to 63.
    Move {
        /// UCI notation.
        uci: String,
        /// SAN notation.
        san: String,
        /// Origin square.
        from: u8,
        /// Destination square.
        to: u8,
        /// Promotion piece.
        promotion: Option<PieceKind>,
        /// Whether the move castles.
        castle: bool,
        /// Whether the move captures en passant.
        en_passant: bool,
    }
}

model! {
    /// Outcome of a finished game.
    GameResult {
        /// How the game ended.
        kind: ResultKind,
        /// Winner, or `None` for a draw.
        winner: Option<Color>,
        /// Human-readable outcome.
        text: String,
    }
}

model! {
    /// A piece on the board.
    Piece {
        /// Colour.
        color: Color,
        /// Type.
        kind: PieceKind,
    }
}

model! {
    /// A draw the side to move may claim.
    DrawClaim {
        /// Move that must accompany the claim, if any.
        uci: Option<String>,
        /// Rule behind the claim.
        reason: String,
    }
}

model! {
    /// A move already played.
    HistoryItem {
        /// UCI notation.
        uci: String,
        /// SAN notation.
        san: String,
        /// Origin square.
        from: u8,
        /// Destination square.
        to: u8,
    }
}

model! {
    /// Recognized opening.
    Opening {
        /// ECO code.
        eco: String,
        /// Opening name.
        name: String,
    }
}

model! {
    /// Strategic reading of a position.
    Reading {
        /// Positional score.
        position: i32,
        /// Material score.
        material: i32,
        /// White's strength.
        white_strength: Option<String>,
        /// Black's strength.
        black_strength: Option<String>,
        /// White's target.
        white_target: Option<String>,
        /// Black's target.
        black_target: Option<String>,
        /// White's minor-piece plan.
        white_minor_plan: Option<String>,
        /// Black's minor-piece plan.
        black_minor_plan: Option<String>,
    }
}

model! {
    /// Full engine state for a position.
    PositionState {
        /// Current FEN.
        fen: String,
        /// Side to move.
        side: Color,
        /// Whether the side to move is in check.
        in_check: bool,
        /// Fullmove number.
        fullmove: u16,
        /// Halfmove clock.
        halfmove: u16,
        /// The 64 squares, indexed like [`Move::from`].
        board: Vec<Option<Piece>>,
        /// Legal moves.
        legal: Vec<Move>,
        /// Available draw claims.
        draw_claims: Vec<DrawClaim>,
        /// Moves played from the start FEN.
        history: Vec<HistoryItem>,
        /// Outcome, or `None` while the game continues.
        result: Option<GameResult>,
        /// Whether the result was adjudicated.
        adjudicated: bool,
        /// UCI `position` command that replays the game.
        position: String,
        /// Plain-language explanation of the position.
        position_explanation: Option<String>,
        /// Strategic reading.
        reading: Option<Reading>,
        /// Recognized opening.
        opening: Option<Opening>,
    }
}

model! {
    /// Legal moves and draw claims.
    LegalMovesResponse {
        /// Current FEN.
        fen: String,
        /// Side to move.
        side: Color,
        /// Whether the side to move is in check.
        in_check: bool,
        /// Outcome, or `None` while the game continues.
        result: Option<GameResult>,
        /// Legal moves.
        legal: Vec<Move>,
        /// Available draw claims.
        draw_claims: Vec<DrawClaim>,
    }
}

/// An applied move and the state after it.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[non_exhaustive]
pub struct MoveResponse {
    /// The applied move.
    #[serde(rename = "move")]
    pub mv: Move,
    /// State after the move.
    pub state: PositionState,
}

model! {
    /// One step of the engine's reasoning trace.
    StepNote {
        /// Procedure step, 1 to 7.
        step: u8,
        /// Step title.
        title: String,
        /// Explanation.
        text: String,
        /// Whether this step decided the move.
        decisive: bool,
    }
}

model! {
    /// An explained engine decision.
    Decision {
        /// UCI notation.
        uci: String,
        /// SAN notation.
        san: String,
        /// Origin square.
        from: u8,
        /// Destination square.
        to: u8,
        /// Rule or tactic behind the move.
        source: DecisionSource,
        /// Display label for the source.
        label: String,
        /// Deciding procedure step, 1 to 7.
        step: Option<u8>,
        /// One-line explanation.
        summary: String,
        /// Reasoning trace.
        notes: Vec<StepNote>,
        /// Expected line.
        line: String,
        /// Formatted evaluation.
        evaluation: Option<String>,
    }
}

model! {
    /// Analysis of a position.
    AnalyzeResponse {
        /// Engine state.
        state: PositionState,
        /// Decision, or `None` when the game is over.
        decision: Option<Decision>,
    }
}

model! {
    /// The engine's chosen move.
    BestMoveResponse {
        /// UCI move, or `0000` when no legal move exists. See [`BestMoveResponse::uci`].
        bestmove: String,
        /// SAN notation.
        san: Option<String>,
        /// State of the searched position, before the chosen move.
        state: PositionState,
    }
}

impl BestMoveResponse {
    /// The chosen UCI move, or `None` when no legal move exists.
    pub fn uci(&self) -> Option<&str> {
        (self.bestmove != "0000").then_some(self.bestmove.as_str())
    }
}

model! {
    /// An exported game.
    PgnResponse {
        /// PGN text.
        pgn: String,
        /// Result token.
        result: PgnResult,
        /// FEN the game started from.
        start_fen: String,
    }
}

model! {
    /// A term's middlegame and endgame scores.
    ScorePair {
        /// White's scores.
        white: [i32; 2],
        /// Black's scores.
        black: [i32; 2],
        /// White minus Black.
        net: [i32; 2],
    }
}

model! {
    /// Classical evaluation terms.
    EvalTerms {
        /// Material.
        material: ScorePair,
        /// Piece placement.
        position: ScorePair,
        /// Mobility.
        mobility: ScorePair,
        /// Pawn structure total.
        pawns: ScorePair,
        /// Piece total.
        pieces: ScorePair,
        /// King safety total.
        king: ScorePair,
        /// Doubled pawns.
        doubled_pawns: ScorePair,
        /// Isolated pawns.
        isolated_pawns: ScorePair,
        /// Passed pawns.
        passed_pawns: ScorePair,
        /// Connected pawns.
        connected_pawns: ScorePair,
        /// Bishop pair.
        bishop_pair: ScorePair,
        /// Rook on an open file.
        rook_open_file: ScorePair,
        /// Rook on a semi-open file.
        rook_semi_open_file: ScorePair,
        /// Rook on the seventh rank.
        rook_seventh: ScorePair,
        /// King shelter.
        king_shelter: ScorePair,
        /// King attacks.
        king_attacks: ScorePair,
    }
}

model! {
    /// Static classical evaluation breakdown.
    EvalBreakdown {
        /// Evaluated FEN.
        fen: String,
        /// Side to move.
        side_to_move: Color,
        /// Always `classical-only`.
        eval_kind: String,
        /// Game phase.
        phase: i32,
        /// Opening phase value, always 24.
        max_phase: i32,
        /// Endgame scale.
        scale: i32,
        /// Middlegame score.
        mg: i32,
        /// Endgame score.
        eg: i32,
        /// Endgame score after scaling.
        scaled_eg: i32,
        /// Blended score from White's side.
        white_total: i32,
        /// Tempo bonus.
        tempo: i32,
        /// Final score from the side to move.
        side_to_move_eval: i32,
        /// Individual terms.
        terms: EvalTerms,
    }
}
