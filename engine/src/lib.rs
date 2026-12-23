//! The Epsilon Chess engine.
//!
//! Bitboard move generation with make/unmake, alpha-beta search and a UCI front end
//! (`epsilon-engine`). The macOS app keeps its Swift rules and procedure explanations and
//! will call this search through a C interface.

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

// Compile the same renderer into the Mac static library only.
#[cfg(target_os = "macos")]
#[path = "../../board/src/lib.rs"]
pub mod shared_board;
