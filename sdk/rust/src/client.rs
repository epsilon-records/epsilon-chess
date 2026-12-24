//! The HTTP client: configuration, one method per API operation, and response decoding.
//!
//! All operations go through the same two private helpers, `get` and `post`, and then through
//! `decode`, which sorts responses into results and errors. Error messages never contain header
//! values or the configured URL, since both may hold credentials.

use std::time::Duration;

use serde::de::DeserializeOwned;
use serde::Serialize;
use ureq::http::header::{HeaderMap, HeaderName, HeaderValue};
use ureq::http::{Response, Uri};
use ureq::{Agent, Body};

use crate::error::TransportError;
use crate::{
    AnalyzeResponse, ApiError, BestMoveResponse, Error, EvalBreakdown, HealthResponse,
    LegalMovesResponse, MoveRequest, MoveResponse, PgnResponse, PositionRequest, PositionState,
    SearchRequest,
};

/// Default server address, matching the contract and `epsilon-api`.
pub const DEFAULT_BASE_URL: &str = "http://127.0.0.1:8787";
/// Default whole-request timeout. It exceeds the server's default 35 s search timeout, so
/// the structured `timeout` error normally arrives first.
pub const DEFAULT_TIMEOUT: Duration = Duration::from_secs(40);
/// Default connection timeout.
pub const DEFAULT_CONNECT_TIMEOUT: Duration = Duration::from_secs(5);

/// Largest response body that is read. It protects the caller's memory if the address turns out
/// to be some other server.
const MAX_RESPONSE_BYTES: u64 = 8 * 1024 * 1024;
/// How much of an unexpected error body is kept for diagnostics, in characters.
const MAX_ERROR_CHARS: usize = 512;
/// Set by the SDK or the HTTP layer; the server rejects duplicated headers.
const RESERVED_HEADERS: [&str; 8] = [
    "accept",
    "connection",
    "content-length",
    "content-type",
    "expect",
    "host",
    "transfer-encoding",
    "user-agent",
];

/// Configures a [`Client`].
#[derive(Clone, Debug)]
#[must_use]
pub struct ClientBuilder {
    /// Server root as given; checked by [`ClientBuilder::build`].
    base_url: String,
    /// Limit for a whole request.
    timeout: Duration,
    /// Limit for opening a connection.
    connect_timeout: Duration,
    /// Value of the `User-Agent` header.
    user_agent: String,
    /// Whether to honour the proxy environment variables.
    env_proxy: bool,
    /// Extra headers, or the first problem found in one. Keeping the error here lets
    /// [`ClientBuilder::header`] stay chainable; [`ClientBuilder::build`] reports it.
    headers: Result<HeaderMap, String>,
}

impl ClientBuilder {
    /// Set the server root, without `/v1`. A path prefix is allowed.
    pub fn base_url(mut self, base_url: impl Into<String>) -> Self {
        self.base_url = base_url.into();
        self
    }

    /// Set the timeout for a whole request, including connecting and reading the body.
    pub fn timeout(mut self, timeout: Duration) -> Self {
        self.timeout = timeout;
        self
    }

    /// Set the timeout for opening a connection.
    pub fn connect_timeout(mut self, timeout: Duration) -> Self {
        self.connect_timeout = timeout;
        self
    }

    /// Replace the default `epsilon-chess-sdk/VERSION` user agent.
    pub fn user_agent(mut self, user_agent: impl Into<String>) -> Self {
        self.user_agent = user_agent.into();
        self
    }

    /// Use the proxy from the standard proxy environment
    /// variables. Off by default, because the default server is local.
    pub fn env_proxy(mut self, enabled: bool) -> Self {
        self.env_proxy = enabled;
        self
    }

    /// Send an extra header with every request, replacing any earlier value.
    ///
    /// Use `.header("Authorization", "Bearer ...")` for a server that sets
    /// `EPSILON_API_KEY`, or for a reverse proxy that needs credentials. Values are hidden
    /// from `Debug` output. Send credentials over `https://` except on loopback.
    ///
    /// An invalid name or value, or a header that the SDK sets itself, is reported by
    /// [`ClientBuilder::build`].
    pub fn header(mut self, name: &str, value: &str) -> Self {
        self.headers = self.headers.and_then(|mut headers| {
            // Narrower than HTTP, which also allows characters such as `_`.
            let valid = name.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-');
            let key = HeaderName::from_bytes(name.as_bytes())
                .ok()
                .filter(|_| valid)
                .ok_or_else(|| format!("invalid header name {name:?}"))?;
            if RESERVED_HEADERS.contains(&key.as_str()) {
                return Err(format!("header {key} is managed by the SDK"));
            }
            // Never echo the value: it may be a credential.
            let mut value =
                HeaderValue::from_str(value).map_err(|_| format!("invalid value for {key}"))?;
            value.set_sensitive(true);
            headers.insert(key, value);
            Ok(headers)
        });
        self
    }

    /// Validate the configuration and build the client. No request is sent.
    ///
    /// # Errors
    ///
    /// Returns [`Error::Config`] for an invalid base URL, header or user agent, or a timeout of
    /// zero.
    pub fn build(self) -> Result<Client, Error> {
        let base_url = check_base_url(&self.base_url).map_err(Error::Config)?;
        let headers = self.headers.map_err(Error::Config)?;
        if self.timeout.is_zero() || self.connect_timeout.is_zero() {
            return Err(Error::Config("timeouts must be greater than zero".into()));
        }
        if HeaderValue::from_str(&self.user_agent).is_err() {
            return Err(Error::Config("invalid user agent".into()));
        }
        let mut config = Agent::config_builder()
            // Read error responses like any other, so that `decode` can use their body.
            .http_status_as_error(false)
            // A redirected POST would lose its body, and extra headers may be credentials.
            .max_redirects(0)
            .timeout_global(Some(self.timeout))
            .timeout_connect(Some(self.connect_timeout))
            .accept("application/json")
            .user_agent(self.user_agent);
        if !self.env_proxy {
            config = config.proxy(None);
        }
        Ok(Client {
            agent: config.build().new_agent(),
            base_url,
            headers,
        })
    }
}

/// Checks a server root and removes trailing slashes, so that paths can be appended.
///
/// # Errors
///
/// Returns a message for a scheme other than HTTP (or HTTPS with the `rustls` feature), a
/// missing host, an invalid port, credentials, a query or a fragment.
fn check_base_url(text: &str) -> Result<String, String> {
    // Never echo the URL: a mistaken one may contain credentials.
    let uri: Uri = text.parse().map_err(|_| "base URL is not a valid URL")?;
    match uri.scheme_str() {
        Some("http") => {}
        Some("https") if cfg!(feature = "rustls") => {}
        Some("https") => return Err("https needs the `rustls` crate feature".into()),
        _ => return Err("base URL must start with http:// or https://".into()),
    }
    let authority = uri.authority().map_or("", |authority| authority.as_str());
    if authority.contains('@') {
        return Err("base URL must not contain credentials; use a header".into());
    }
    let host = uri.host().unwrap_or("");
    if host.is_empty() {
        return Err("base URL needs a host".into());
    }
    // `Uri` accepts an out-of-range port, and the HTTP layer would then use the default one.
    if authority != host && uri.port_u16().is_none() {
        return Err("base URL has an invalid port".into());
    }
    // Look in the original text, because parsing a `Uri` drops the fragment.
    if text.contains(['?', '#']) {
        return Err("base URL must not contain a query or fragment".into());
    }
    Ok(text.trim_end_matches('/').to_string())
}

/// Blocking client for the Epsilon Chess API.
///
/// Clones share a connection pool, and a client can be used from several threads.
#[derive(Clone, Debug)]
pub struct Client {
    /// HTTP agent with the connection pool and timeouts.
    agent: Agent,
    /// Checked server root without a trailing slash.
    base_url: String,
    /// Extra headers for every request.
    headers: HeaderMap,
}

impl Client {
    /// Create a client for a server root such as `http://127.0.0.1:8787`, with default
    /// settings. No request is sent.
    ///
    /// # Errors
    ///
    /// Returns [`Error::Config`] if the base URL is invalid.
    pub fn new(base_url: impl Into<String>) -> Result<Self, Error> {
        Self::builder().base_url(base_url).build()
    }

    /// Start from the default settings and [`DEFAULT_BASE_URL`].
    pub fn builder() -> ClientBuilder {
        ClientBuilder {
            base_url: DEFAULT_BASE_URL.into(),
            timeout: DEFAULT_TIMEOUT,
            connect_timeout: DEFAULT_CONNECT_TIMEOUT,
            user_agent: concat!("epsilon-chess-sdk/", env!("CARGO_PKG_VERSION")).into(),
            env_proxy: false,
            headers: Ok(HeaderMap::new()),
        }
    }

    /// `GET /v1/health`: liveness and API version.
    ///
    /// # Errors
    ///
    /// Fails if no valid response arrives; see [`Error`].
    pub fn health(&self) -> Result<HealthResponse, Error> {
        self.get("/v1/health")
    }

    /// `GET /v1/openapi.json`: the server's OpenAPI contract.
    ///
    /// # Errors
    ///
    /// Fails if no valid response arrives; see [`Error`].
    pub fn openapi(&self) -> Result<serde_json::Value, Error> {
        self.get("/v1/openapi.json")
    }

    /// `POST /v1/position`: replay a position and return the full engine state.
    ///
    /// # Errors
    ///
    /// Returns [`Error::Validation`] without sending anything if the request exceeds a limit,
    /// and otherwise any error of the exchange, such as [`Error::Api`] for an illegal move.
    pub fn position(&self, request: &PositionRequest) -> Result<PositionState, Error> {
        request.validate()?;
        self.post("/v1/position", request)
    }

    /// `POST /v1/legal-moves`: legal moves and draw claims.
    ///
    /// # Errors
    ///
    /// As for [`Client::position`].
    pub fn legal_moves(&self, request: &PositionRequest) -> Result<LegalMovesResponse, Error> {
        request.validate()?;
        self.post("/v1/legal-moves", request)
    }

    /// `POST /v1/move`: apply one move and return the new state.
    ///
    /// # Errors
    ///
    /// As for [`Client::position`].
    pub fn apply_move(&self, request: &MoveRequest) -> Result<MoveResponse, Error> {
        request.validate()?;
        self.post("/v1/move", request)
    }

    /// `POST /v1/eval`: static classical evaluation breakdown.
    ///
    /// # Errors
    ///
    /// As for [`Client::position`].
    pub fn evaluate(&self, request: &PositionRequest) -> Result<EvalBreakdown, Error> {
        request.validate()?;
        self.post("/v1/eval", request)
    }

    /// `POST /v1/pgn`: export a game as PGN.
    ///
    /// # Errors
    ///
    /// As for [`Client::position`].
    pub fn export_pgn(&self, request: &PositionRequest) -> Result<PgnResponse, Error> {
        request.validate()?;
        self.post("/v1/pgn", request)
    }

    /// `POST /v1/analyze`: explain the engine's decision.
    ///
    /// # Errors
    ///
    /// As for [`Client::position`]. A search can also fail with
    /// [`ErrorCode::Busy`](crate::ErrorCode::Busy) or
    /// [`ErrorCode::Timeout`](crate::ErrorCode::Timeout).
    pub fn analyze(&self, request: &SearchRequest) -> Result<AnalyzeResponse, Error> {
        request.validate()?;
        self.post("/v1/analyze", request)
    }

    /// `POST /v1/bestmove`: choose one move without applying it.
    ///
    /// # Errors
    ///
    /// As for [`Client::analyze`].
    pub fn best_move(&self, request: &SearchRequest) -> Result<BestMoveResponse, Error> {
        request.validate()?;
        self.post("/v1/bestmove", request)
    }

    /// Sends a GET request with the extra headers and decodes the response.
    fn get<T: DeserializeOwned>(&self, path: &str) -> Result<T, Error> {
        let mut request = self.agent.get(format!("{}{path}", self.base_url));
        for (name, value) in &self.headers {
            request = request.header(name, value);
        }
        decode(request.call())
    }

    /// Sends a JSON body with the extra headers and decodes the response.
    fn post<T: DeserializeOwned>(&self, path: &str, body: &impl Serialize) -> Result<T, Error> {
        // Request types hold only strings and integers, so this cannot fail in practice.
        let body = serde_json::to_vec(body).map_err(|error| Error::Config(error.to_string()))?;
        let mut request = self
            .agent
            .post(format!("{}{path}", self.base_url))
            .header("Content-Type", "application/json");
        for (name, value) in &self.headers {
            request = request.header(name, value);
        }
        // A byte slice has a known length; the server does not accept chunked bodies.
        decode(request.send(&body[..]))
    }
}

/// Turns the outcome of a request into a typed result.
///
/// # Errors
///
/// * [`Error::Transport`]: no complete response, or a body over the size cap.
/// * [`Error::Decode`]: status 200, but not the expected JSON.
/// * [`Error::Api`]: another status with the API's error body.
/// * [`Error::Http`]: another status with any other body, for example from a proxy.
fn decode<T: DeserializeOwned>(response: Result<Response<Body>, ureq::Error>) -> Result<T, Error> {
    let transport = |error| Error::Transport(TransportError::new(error));
    let mut response = response.map_err(transport)?;
    let status = response.status().as_u16();
    let body = response
        .body_mut()
        .with_config()
        .limit(MAX_RESPONSE_BYTES)
        .read_to_vec()
        .map_err(transport)?;
    // 200 is the only success status in the contract.
    if status == 200 {
        return serde_json::from_slice(&body).map_err(Error::Decode);
    }
    Err(match ApiError::parse(status, &body) {
        Some(error) => Error::Api(error),
        None => Error::Http {
            status,
            body: String::from_utf8_lossy(&body)
                .chars()
                .take(MAX_ERROR_CHARS)
                .collect(),
        },
    })
}
