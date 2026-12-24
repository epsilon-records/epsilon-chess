//! Request bodies, their builder methods and the limits checked before sending.
//!
//! Checking here gives an immediate, precise error for a mistake that the server would refuse
//! anyway. Only sizes and ranges are checked. Whether a FEN is valid or a move legal is left to
//! the server, which has the rules.

use serde::{Deserialize, Serialize};

use crate::ValidationError;

/// Request limits documented by the v1 contract. They are checked before sending.
pub mod limits {
    /// Maximum FEN length in bytes.
    pub const MAX_FEN_BYTES: usize = 128;
    /// Maximum number of replayed moves.
    pub const MAX_MOVES: usize = 256;
    /// Maximum length of one SAN or UCI token in bytes.
    pub const MAX_MOVE_BYTES: usize = 16;
    /// Maximum search depth in plies.
    pub const MAX_DEPTH: u32 = 16;
    /// Maximum search time in milliseconds.
    pub const MAX_MOVETIME_MS: u32 = 30_000;
    /// Maximum search nodes.
    pub const MAX_NODES: u32 = 2_000_000;
    /// Lowest approximate playing-strength cap.
    pub const MIN_ELO: u32 = 1_000;
    /// Highest approximate playing-strength cap.
    pub const MAX_ELO: u32 = 2_400;
}

/// Checks the length and characters of one move token. `field` is the JSON name for the error.
fn check_token(field: &'static str, token: &str) -> Result<(), ValidationError> {
    if token.is_empty() || token.len() > limits::MAX_MOVE_BYTES {
        let message = format!("tokens must be 1..={} bytes", limits::MAX_MOVE_BYTES);
        return Err(ValidationError::new(field, message));
    }
    if token.chars().any(|c| c.is_whitespace() || c.is_control()) {
        let message = "tokens must not contain whitespace or control characters";
        return Err(ValidationError::new(field, message));
    }
    Ok(())
}

/// Checks the fields shared by all requests. An absent FEN is fine, an empty one is not.
fn check_position(fen: Option<&str>, moves: &[String]) -> Result<(), ValidationError> {
    if fen.is_some_and(|fen| fen.is_empty() || fen.len() > limits::MAX_FEN_BYTES) {
        let message = format!("must be 1..={} bytes", limits::MAX_FEN_BYTES);
        return Err(ValidationError::new("fen", message));
    }
    if moves.len() > limits::MAX_MOVES {
        let message = format!("must not contain more than {} entries", limits::MAX_MOVES);
        return Err(ValidationError::new("moves", message));
    }
    moves
        .iter()
        .try_for_each(|token| check_token("moves", token))
}

/// Checks an optional number against an inclusive range.
fn check_range(
    field: &'static str,
    value: Option<u32>,
    min: u32,
    max: u32,
) -> Result<(), ValidationError> {
    match value {
        Some(value) if !(min..=max).contains(&value) => Err(ValidationError::new(
            field,
            format!("must be {min}..={max}"),
        )),
        _ => Ok(()),
    }
}

/// The `fen` and `moves` setters, which all three request types share. The API's JSON objects
/// are flat, so the types repeat these fields instead of nesting a [`PositionRequest`].
macro_rules! position_setters {
    () => {
        /// Set the canonical six-field start FEN. Defaults to the standard position.
        pub fn fen(mut self, fen: impl Into<String>) -> Self {
            self.fen = Some(fen.into());
            self
        }

        /// Set the SAN or UCI moves replayed from the start FEN, in order.
        pub fn moves<I>(mut self, moves: I) -> Self
        where
            I: IntoIterator,
            I::Item: Into<String>,
        {
            self.moves = moves.into_iter().map(Into::into).collect();
            self
        }
    };
}

/// A position: a start FEN plus the moves played from it.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
#[non_exhaustive]
pub struct PositionRequest {
    /// Start FEN, or the standard position when absent.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub fen: Option<String>,
    /// SAN or UCI moves replayed from the start FEN.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub moves: Vec<String>,
}

impl PositionRequest {
    /// The standard start position.
    pub fn new() -> Self {
        Self::default()
    }

    position_setters!();

    /// Check the documented limits. The client does this before sending.
    ///
    /// # Errors
    ///
    /// Returns the first field that breaks a limit.
    pub fn validate(&self) -> Result<(), ValidationError> {
        check_position(self.fen.as_deref(), &self.moves)
    }
}

/// A position plus one move to apply to it.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
#[non_exhaustive]
pub struct MoveRequest {
    /// Start FEN, or the standard position when absent.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub fen: Option<String>,
    /// SAN or UCI moves replayed from the start FEN.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub moves: Vec<String>,
    /// SAN or UCI move to apply.
    // `move` is a Rust keyword, hence the shorter field name.
    #[serde(rename = "move")]
    pub mv: String,
}

impl MoveRequest {
    /// Apply `mv` to the standard start position, unless `fen` or `moves` is set.
    pub fn new(mv: impl Into<String>) -> Self {
        MoveRequest {
            fen: None,
            moves: Vec::new(),
            mv: mv.into(),
        }
    }

    position_setters!();

    /// Check the documented limits. The client does this before sending.
    ///
    /// # Errors
    ///
    /// Returns the first field that breaks a limit.
    pub fn validate(&self) -> Result<(), ValidationError> {
        check_position(self.fen.as_deref(), &self.moves)?;
        check_token("move", &self.mv)
    }
}

/// A position plus optional search limits.
///
/// With neither `depth` nor `movetime_ms`, the server searches at most 8 plies and
/// 1,500 ms. The two are mutually exclusive.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
#[non_exhaustive]
pub struct SearchRequest {
    /// Start FEN, or the standard position when absent.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub fen: Option<String>,
    /// SAN or UCI moves replayed from the start FEN.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub moves: Vec<String>,
    /// Search depth in plies.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub depth: Option<u32>,
    /// Search time in milliseconds.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub movetime_ms: Option<u32>,
    /// Node ceiling.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub nodes: Option<u32>,
    /// Approximate, uncalibrated playing-strength cap.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub elo: Option<u32>,
}

impl SearchRequest {
    /// Search the standard start position with the server defaults.
    pub fn new() -> Self {
        Self::default()
    }

    position_setters!();

    /// Limit the depth in plies. Mutually exclusive with `movetime_ms`.
    pub fn depth(mut self, plies: u32) -> Self {
        self.depth = Some(plies);
        self
    }

    /// Limit the time in milliseconds. Mutually exclusive with `depth`.
    pub fn movetime_ms(mut self, milliseconds: u32) -> Self {
        self.movetime_ms = Some(milliseconds);
        self
    }

    /// Limit the number of searched nodes.
    pub fn nodes(mut self, nodes: u32) -> Self {
        self.nodes = Some(nodes);
        self
    }

    /// Cap the approximate playing strength (uncalibrated).
    pub fn elo(mut self, elo: u32) -> Self {
        self.elo = Some(elo);
        self
    }

    /// Check the documented limits. The client does this before sending.
    ///
    /// # Errors
    ///
    /// Returns the first field that breaks a limit, or `depth` if it is combined with
    /// `movetime_ms`.
    pub fn validate(&self) -> Result<(), ValidationError> {
        check_position(self.fen.as_deref(), &self.moves)?;
        check_range("depth", self.depth, 1, limits::MAX_DEPTH)?;
        check_range("movetimeMs", self.movetime_ms, 1, limits::MAX_MOVETIME_MS)?;
        check_range("nodes", self.nodes, 1, limits::MAX_NODES)?;
        check_range("elo", self.elo, limits::MIN_ELO, limits::MAX_ELO)?;
        if self.depth.is_some() && self.movetime_ms.is_some() {
            let message = "must not be combined with movetimeMs";
            return Err(ValidationError::new("depth", message));
        }
        Ok(())
    }
}

/// Searches the given position, without limits of its own until they are set.
impl From<PositionRequest> for SearchRequest {
    fn from(position: PositionRequest) -> Self {
        SearchRequest {
            fen: position.fen,
            moves: position.moves,
            ..Self::default()
        }
    }
}
