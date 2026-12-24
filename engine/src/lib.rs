//! The Epsilon Chess engine: a classical, dependency-free chess engine and rules library.
//!
//! Everything the engine decides can be traced to code in this crate: bitboard move generation,
//! a hand-written evaluation in centipawns and an alpha-beta search. There is no learned model
//! and there are no Cargo dependencies. `scripts/audit_classical.py` enforces both, and
//! `docs/classical-audit.md` describes the checks.
//!
//! # Layers, from the bottom up
//!
//! * [`types`]: squares, piece kinds and the packed [`Move`].
//! * [`attacks`]: precomputed attack sets for every piece.
//! * [`board`]: the mutable position, with FEN, move generation, make/unmake, hashing and
//!   static exchange evaluation.
//! * [`rules`] and [`game`]: legal-move wording, draw rules and results for whole games.
//! * [`eval`]: the static evaluation and its itemised explanation.
//! * [`search`]: principal-variation search, the transposition table and threads.
//! * [`procedure`]: the step-by-step human-style move choice shown to learners.
//! * [`book`], [`strength`] and [`control`]: opening book, reduced playing strength and square
//!   control.
//! * [`bughouse`]: a two-board variant built on the same rules.
//! * [`ffi`]: the C interface linked by the macOS app.
//!
//! The UCI program `epsilon-engine` lives in `src/bin/uci.rs` and is a client of this library,
//! as are the HTTP API and the neural experiment in sibling crates.
//!
//! # Conventions used throughout
//!
//! * Squares are numbered 0 to 63 from a1 to h8, rank by rank, so `square & 7` is the file and
//!   `square >> 3` is the rank, both counted from zero.
//! * Colors are plain indices: White is 0 and Black is 1.
//! * Scores are centipawns (100 is about one pawn). Search scores are relative to the side to
//!   move unless a comment says otherwise.
//! * A ply is one move by one side. A full move is two plies.

pub mod attacks;
pub mod board;
pub mod book;
pub mod bughouse;
pub mod control;
pub mod eval;
pub mod ffi;
pub mod game;
pub mod procedure;
pub mod rules;
pub mod search;
pub mod strength;
pub mod types;

pub use board::{Board, START_FEN};
pub use game::{Game, GameResult};
pub use search::{Limits, SearchLine, Searcher};
pub use types::Move;

mod quality;
mod setup;
pub use setup::validate as validate_fen;

// Compile the same renderer into the Mac static library only, so the app links one archive for
// both the engine and the board. Other targets use the separate `epsilon-board` crate.
#[cfg(target_os = "macos")]
#[path = "../../board/src/lib.rs"]
pub mod shared_board;
