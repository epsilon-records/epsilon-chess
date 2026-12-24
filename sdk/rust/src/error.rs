//! Everything that can go wrong with a request, as one [`Error`] enum with structured details.
//!
//! The public types are `#[non_exhaustive]`, so that later versions can add variants and fields
//! without breaking callers.

use std::error::Error as StdError;
use std::fmt;

use serde::Deserialize;

/// Any failure returned by the SDK.
#[derive(Debug)]
#[non_exhaustive]
pub enum Error {
    /// The client was built with an invalid base URL, header or timeout.
    Config(String),
    /// The request breaks a documented API limit. Nothing was sent.
    Validation(ValidationError),
    /// No complete HTTP response was received.
    Transport(TransportError),
    /// The API rejected the request with its documented error body.
    Api(ApiError),
    /// An unexpected HTTP status without an API error body, usually from a proxy.
    /// Redirects are not followed, so they are reported here too.
    Http {
        /// HTTP status code.
        status: u16,
        /// Start of the response body, for diagnostics.
        body: String,
    },
    /// A successful response did not match the v1 contract.
    Decode(serde_json::Error),
}

impl Error {
    /// Whether sending the same request again may succeed: the server was busy, a gateway
    /// was unavailable or the connection could not be opened.
    ///
    /// The SDK never retries by itself. Repeating is always safe because no v1 operation
    /// changes server state. Timeouts are excluded, as an identical search tends to time
    /// out again; reduce its limits instead.
    pub fn is_retryable(&self) -> bool {
        // Too many requests, bad gateway, service unavailable.
        let transient = |status: u16| matches!(status, 429 | 502 | 503);
        match self {
            Error::Api(error) => error.code == ErrorCode::Busy || transient(error.status),
            Error::Http { status, .. } => transient(*status),
            Error::Transport(error) => error.kind == TransportErrorKind::Connect,
            _ => false,
        }
    }
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Error::Config(message) => write!(f, "invalid client configuration: {message}"),
            Error::Validation(error) => error.fmt(f),
            Error::Transport(error) => error.fmt(f),
            Error::Api(error) => error.fmt(f),
            Error::Http { status, .. } => write!(f, "unexpected HTTP status {status}"),
            Error::Decode(error) => write!(f, "response does not match the v1 contract: {error}"),
        }
    }
}

impl StdError for Error {
    fn source(&self) -> Option<&(dyn StdError + 'static)> {
        match self {
            // Display already includes these messages, so expose only deeper causes.
            Error::Transport(error) => error.source(),
            _ => None,
        }
    }
}

impl From<ValidationError> for Error {
    fn from(error: ValidationError) -> Self {
        Error::Validation(error)
    }
}

/// A request field that breaks a documented limit.
#[derive(Clone, Debug, PartialEq, Eq)]
#[non_exhaustive]
pub struct ValidationError {
    /// JSON name of the offending field.
    pub field: &'static str,
    /// What the field must satisfy.
    pub message: String,
}

impl ValidationError {
    /// Creates an error for the field with this JSON name. The message continues the sentence
    /// "invalid request: FIELD ...".
    pub(crate) fn new(field: &'static str, message: impl Into<String>) -> Self {
        ValidationError {
            field,
            message: message.into(),
        }
    }
}

impl fmt::Display for ValidationError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "invalid request: {} {}", self.field, self.message)
    }
}

impl StdError for ValidationError {}

/// Broad cause of a [`TransportError`].
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[non_exhaustive]
pub enum TransportErrorKind {
    /// A client-side timeout expired.
    Timeout,
    /// The host could not be resolved or the connection could not be opened.
    Connect,
    /// TLS negotiation or certificate verification failed.
    Tls,
    /// The response body exceeded the SDK safety cap.
    ResponseTooLarge,
    /// Any other I/O or protocol failure.
    Other,
}

/// A failure below the HTTP response level.
#[derive(Debug)]
#[non_exhaustive]
pub struct TransportError {
    /// Broad cause, suitable for matching.
    pub kind: TransportErrorKind,
    /// The underlying error. Boxed and private, so that the HTTP library is not part of the
    /// public API.
    source: Box<dyn StdError + Send + Sync>,
}

impl TransportError {
    /// Classifies an error of the HTTP library.
    pub(crate) fn new(error: ureq::Error) -> Self {
        use std::io::ErrorKind as Io;
        use TransportErrorKind as Kind;
        let kind = match &error {
            ureq::Error::Timeout(_) => Kind::Timeout,
            ureq::Error::HostNotFound | ureq::Error::ConnectionFailed => Kind::Connect,
            ureq::Error::Tls(_) => Kind::Tls,
            #[cfg(feature = "rustls")]
            ureq::Error::Rustls(_) => Kind::Tls,
            ureq::Error::BodyExceedsLimit(_) => Kind::ResponseTooLarge,
            ureq::Error::Io(io) => match io.kind() {
                // Some platforms report an expired socket timeout as `WouldBlock`.
                Io::TimedOut | Io::WouldBlock => Kind::Timeout,
                Io::ConnectionRefused | Io::HostUnreachable | Io::NetworkUnreachable => {
                    Kind::Connect
                }
                _ => Kind::Other,
            },
            _ => Kind::Other,
        };
        TransportError {
            kind,
            source: Box::new(error),
        }
    }
}

impl fmt::Display for TransportError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self.kind {
            TransportErrorKind::Timeout => "request timed out",
            TransportErrorKind::Connect => "could not connect to the API",
            TransportErrorKind::Tls => "TLS failure",
            TransportErrorKind::ResponseTooLarge => "response body is too large",
            TransportErrorKind::Other => "HTTP transport failure",
        })
    }
}

impl StdError for TransportError {
    fn source(&self) -> Option<&(dyn StdError + 'static)> {
        Some(self.source.as_ref())
    }
}

/// A documented API error response.
#[derive(Clone, Debug, PartialEq, Eq)]
#[non_exhaustive]
pub struct ApiError {
    /// HTTP status code.
    pub status: u16,
    /// Machine-readable code.
    pub code: ErrorCode,
    /// Human-readable explanation from the server.
    pub message: String,
}

impl ApiError {
    /// Reads the API's error body, `{"error": {"code": ..., "message": ...}}`. Returns `None`
    /// for any other body; unknown extra fields are ignored.
    pub(crate) fn parse(status: u16, body: &[u8]) -> Option<Self> {
        /// The outer object.
        #[derive(Deserialize)]
        struct Envelope {
            error: Detail,
        }
        /// The inner object.
        #[derive(Deserialize)]
        struct Detail {
            code: String,
            message: String,
        }
        let Envelope { error } = serde_json::from_slice(body).ok()?;
        Some(ApiError {
            status,
            code: ErrorCode::from(error.code),
            message: error.message,
        })
    }
}

impl fmt::Display for ApiError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(
            f,
            "API error {} ({}): {}",
            self.status, self.code, self.message
        )
    }
}

impl StdError for ApiError {}

/// Defines [`ErrorCode`] and its conversions from one table, so that a code and its text cannot
/// get out of step.
macro_rules! error_codes {
    ($($(#[$doc:meta])* $variant:ident = $text:literal,)*) => {
        /// Machine-readable code in an API error response.
        #[derive(Clone, Debug, PartialEq, Eq)]
        #[non_exhaustive]
        pub enum ErrorCode {
            $($(#[$doc])* $variant,)*
            /// A code this SDK version does not know.
            Other(String),
        }

        impl ErrorCode {
            /// The code as sent by the server.
            pub fn as_str(&self) -> &str {
                match self {
                    $(ErrorCode::$variant => $text,)*
                    ErrorCode::Other(code) => code,
                }
            }
        }

        impl From<String> for ErrorCode {
            fn from(code: String) -> Self {
                match code.as_str() {
                    $($text => ErrorCode::$variant,)*
                    _ => ErrorCode::Other(code),
                }
            }
        }
    };
}

error_codes! {
    /// Malformed request or a limit was exceeded (400).
    InvalidRequest = "invalid_request",
    /// The server requires an API key and the request has none or a wrong one (401).
    Unauthorized = "unauthorized",
    /// The FEN is malformed or inconsistent (400).
    InvalidFen = "invalid_fen",
    /// A move is not legal in its position (422).
    IllegalMove = "illegal_move",
    /// A move was supplied after the game ended (422).
    GameOver = "game_over",
    /// The request body is too large (413).
    PayloadTooLarge = "payload_too_large",
    /// The content type is not JSON (415).
    UnsupportedMediaType = "unsupported_media_type",
    /// Unknown route (404).
    NotFound = "not_found",
    /// Wrong method for the route (405).
    MethodNotAllowed = "method_not_allowed",
    /// All search slots or connections are in use (429).
    Busy = "busy",
    /// The search exceeded the server time limit (504).
    Timeout = "timeout",
    /// Unexpected server failure (500).
    InternalError = "internal_error",
}

impl fmt::Display for ErrorCode {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}
