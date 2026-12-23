//! Typed, blocking client for the Epsilon Chess REST API v1.
//!
//! The API is stateless: every request carries a start FEN (the standard position by
//! default) and the SAN or UCI moves played from it.
//!
//! ```no_run
//! use epsilon_chess_sdk::{Client, SearchRequest};
//!
//! # fn main() -> Result<(), epsilon_chess_sdk::Error> {
//! let client = Client::new("http://127.0.0.1:8787")?;
//! let analysis = client.analyze(&SearchRequest::new().moves(["e4", "e5"]).depth(3))?;
//! if let Some(decision) = analysis.decision {
//!     println!("{}: {}", decision.san, decision.summary);
//! }
//! # Ok(())
//! # }
//! ```
//!
//! See `docs/sdk-rust.md` in the repository for the full guide.

#![forbid(unsafe_code)]
#![warn(missing_docs)]

mod client;
mod error;
mod models;
mod requests;

pub use client::{
    Client, ClientBuilder, DEFAULT_BASE_URL, DEFAULT_CONNECT_TIMEOUT, DEFAULT_TIMEOUT,
};
pub use error::{ApiError, Error, ErrorCode, TransportError, TransportErrorKind, ValidationError};
pub use models::*;
pub use requests::{limits, MoveRequest, PositionRequest, SearchRequest};
