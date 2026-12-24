//! Stateless HTTP/JSON API for the Epsilon Chess engine.
//!
//! The engine library owns all chess rules and search. This crate keeps its own HTTP and JSON
//! plumbing dependency-free, validates requests strictly, bounds resources, and serves the
//! OpenAPI 3.1 contract in `api/openapi.json`.
//!
//! # Structure
//!
//! * This module holds the configuration, the connection handling and a small HTTP/1.x reader
//!   and writer.
//! * `handlers` maps requests to engine calls and builds the replies.
//! * `access` holds the API key and the CORS origins.
//! * [`json`] parses and prints JSON.
//!
//! # Request life cycle
//!
//! Every connection gets a thread and carries one request, after which it is closed. Requests
//! share nothing but the configuration and the number of free search slots. All errors are
//! JSON.

mod access;
mod handlers;
pub mod json;

use std::collections::BTreeMap;
use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

pub use access::{AllowedOrigins, ApiKey, DEFAULT_ALLOWED_ORIGINS};

/// Version prefix of the routes.
pub const API_VERSION: &str = "v1";
/// Default address: local connections only.
pub const DEFAULT_BIND: &str = "127.0.0.1:8787";
/// Default number of searches that may run at once.
pub const DEFAULT_MAX_SEARCHES: usize = 2;
/// Default time limit for a search request. It leaves a margin above [`MAX_MOVETIME_MS`].
pub const DEFAULT_REQUEST_TIMEOUT_MS: u64 = 35_000;
/// Largest accepted request body.
pub const MAX_BODY_BYTES: usize = 32_768;
/// Longest accepted FEN.
pub const MAX_FEN_BYTES: usize = 128;
/// Most moves accepted in one request, in plies.
pub const MAX_MOVES: usize = 256;
/// Longest accepted move text.
pub const MAX_MOVE_BYTES: usize = 16;
/// Largest search depth a client may ask for, in plies.
pub const MAX_DEPTH: u32 = 16;
/// Longest search time a client may ask for.
pub const MAX_MOVETIME_MS: u32 = 30_000;
/// Largest node limit, which also applies if the client gives none.
pub const MAX_NODES: u64 = 2_000_000;
/// Lowest target rating, as in the engine's `strength` module.
pub const MIN_ELO: u32 = 1_000;
/// Highest target rating, as in the engine's `strength` module.
pub const MAX_ELO: u32 = 2_400;
/// Search depth if the client gives neither depth nor time.
pub const DEFAULT_DEPTH: u32 = 8;
/// Search time if the client gives neither depth nor time.
pub const DEFAULT_MOVETIME_MS: u32 = 1_500;
/// Connections open at once, and so threads. Further ones are answered with status 429.
const MAX_CONNECTIONS: usize = 64;
/// Time a client gets to send its request, and again to take the reply.
const CLIENT_TIME: Duration = Duration::from_secs(15);
/// Pause after a failed accept, so that a lasting failure does not keep a processor busy.
const ACCEPT_RETRY: Duration = Duration::from_millis(100);
/// Largest accepted request line and headers together.
const MAX_HEADER_BYTES: usize = 16_384;

/// Server settings.
#[derive(Clone, Debug)]
pub struct Config {
    /// Address and port to listen on.
    pub bind: String,
    /// Searches that may run at once. Further ones are answered with status 429.
    pub max_searches: usize,
    /// Browser origins that may read responses.
    pub allowed_origins: AllowedOrigins,
    /// When set, every route except health and the contract requires this bearer key.
    pub api_key: Option<ApiKey>,
    /// Time limit for a search request in milliseconds.
    pub request_timeout_ms: u64,
}

impl Default for Config {
    fn default() -> Self {
        Config {
            bind: DEFAULT_BIND.to_string(),
            max_searches: DEFAULT_MAX_SEARCHES,
            allowed_origins: AllowedOrigins::default(),
            api_key: None,
            request_timeout_ms: DEFAULT_REQUEST_TIMEOUT_MS,
        }
    }
}

impl Config {
    /// Parses flags with environment fallbacks. A flag takes precedence over its variable.
    ///
    /// # Errors
    ///
    /// Returns a message for unknown flags, missing values, out-of-range numbers and unusable
    /// security settings.
    pub fn from_env_and_args(args: &[String]) -> Result<Self, String> {
        // An empty variable counts as unset, except for the API key below.
        let env = |name: &str| std::env::var(name).ok().filter(|value| !value.is_empty());
        let mut config = Config {
            bind: env("EPSILON_API_BIND").unwrap_or_else(|| DEFAULT_BIND.to_string()),
            max_searches: DEFAULT_MAX_SEARCHES,
            allowed_origins: AllowedOrigins::default(),
            api_key: ApiKey::from_env(std::env::var_os("EPSILON_API_KEY"))?,
            request_timeout_ms: DEFAULT_REQUEST_TIMEOUT_MS,
        };
        // EPSILON_API_CORS_ORIGIN is the older, single-origin name for the same setting.
        if let Some(value) =
            env("EPSILON_API_ALLOWED_ORIGINS").or_else(|| env("EPSILON_API_CORS_ORIGIN"))
        {
            config.allowed_origins = AllowedOrigins::parse(&value)?;
        }
        if let Some(value) = env("EPSILON_API_MAX_SEARCHES") {
            config.max_searches =
                parse_bounded(&value, 1, 64, "EPSILON_API_MAX_SEARCHES")? as usize;
        }
        if let Some(value) = env("EPSILON_API_REQUEST_TIMEOUT_MS") {
            config.request_timeout_ms =
                parse_bounded(&value, 100, 600_000, "EPSILON_API_REQUEST_TIMEOUT_MS")?;
        }
        let mut i = 0;
        while i < args.len() {
            let flag = args[i].as_str();
            let value = args
                .get(i + 1)
                .ok_or_else(|| format!("missing value for {flag}"))?;
            match flag {
                "--bind" => config.bind = value.clone(),
                "--max-searches" => {
                    config.max_searches = parse_bounded(value, 1, 64, "--max-searches")? as usize;
                }
                "--allowed-origins" | "--cors-origin" => {
                    config.allowed_origins = AllowedOrigins::parse(value)?;
                }
                "--request-timeout-ms" => {
                    config.request_timeout_ms =
                        parse_bounded(value, 100, 600_000, "--request-timeout-ms")?;
                }
                other => return Err(format!("unknown option {other:?}")),
            }
            i += 2;
        }
        // A protected server that any website may read from is most likely a mistake.
        if config.api_key.is_some() && config.allowed_origins.allows_any() {
            return Err("allowed origin * cannot be combined with EPSILON_API_KEY; \
                        list exact origins"
                .to_string());
        }
        Ok(config)
    }
}

/// Parses an integer within an inclusive range. `name` is used in the error message.
fn parse_bounded(text: &str, min: u64, max: u64, name: &str) -> Result<u64, String> {
    let value: u64 = text
        .parse()
        .map_err(|_| format!("{name} must be an integer"))?;
    if (min..=max).contains(&value) {
        Ok(value)
    } else {
        Err(format!("{name} must be {min}..={max}"))
    }
}

/// What all connections share.
pub(crate) struct AppState {
    /// The settings.
    pub(crate) config: Config,
    /// The free search slots.
    pub(crate) searches: SearchGate,
}

/// Counts free search slots. There is no queue: a request without a slot fails at once, so load
/// cannot pile up.
pub(crate) struct SearchGate {
    /// Slots still free.
    slots: Mutex<usize>,
}

/// A taken search slot, returned when dropped, on every path including a panic.
pub(crate) struct SearchPermit<'a> {
    /// Where to return the slot.
    gate: &'a SearchGate,
}

impl SearchGate {
    /// A gate with this many slots.
    fn new(slots: usize) -> Self {
        SearchGate {
            slots: Mutex::new(slots),
        }
    }

    /// Takes a slot, or returns `None` if all are in use.
    pub(crate) fn try_acquire(&self) -> Option<SearchPermit<'_>> {
        // The counter is valid even if another thread panicked while holding the lock.
        let mut available = self.slots.lock().unwrap_or_else(|e| e.into_inner());
        if *available == 0 {
            None
        } else {
            *available -= 1;
            Some(SearchPermit { gate: self })
        }
    }
}

impl Drop for SearchPermit<'_> {
    fn drop(&mut self) {
        let mut available = self.gate.slots.lock().unwrap_or_else(|e| e.into_inner());
        *available += 1;
    }
}

/// A parsed request.
pub(crate) struct HttpRequest {
    /// GET, POST or OPTIONS.
    pub(crate) method: String,
    /// Path without the query string, which is ignored.
    pub(crate) path: String,
    /// Headers by lower-case name.
    pub(crate) headers: BTreeMap<String, String>,
    /// The body, at most [`MAX_BODY_BYTES`] long.
    pub(crate) body: Vec<u8>,
}

/// A response before it is written.
pub(crate) struct Reply {
    /// HTTP status code.
    pub(crate) status: u16,
    /// JSON text, or empty for status 204.
    pub(crate) body: String,
}

impl Reply {
    /// A successful JSON reply.
    pub(crate) fn ok(body: String) -> Self {
        Reply { status: 200, body }
    }
}

/// Why a request could not be read.
enum ReadFailure {
    /// Malformed or incomplete, with the reason.
    BadRequest(&'static str),
    /// The body exceeds the limit.
    TooLarge,
}

/// Serves HTTP requests on a bound listener until the process exits.
///
/// # Errors
///
/// None at present: a failure to accept a connection is logged and accepting continues, since most
/// causes, such as too many open files, pass.
pub fn serve(listener: TcpListener, config: Config) -> std::io::Result<()> {
    let state = Arc::new(AppState {
        searches: SearchGate::new(config.max_searches),
        config,
    });
    serve_connections(listener.incoming(), move |stream| {
        // A failed write means that the client is gone.
        let _ = handle_connection(&state, stream, CLIENT_TIME);
    })
}

/// A place among the open connections, given back when dropped, on every path including a panic.
struct ConnectionSlot(Arc<AtomicUsize>);

impl ConnectionSlot {
    /// Takes a place.
    fn new(active: &Arc<AtomicUsize>) -> Self {
        active.fetch_add(1, Ordering::SeqCst);
        ConnectionSlot(Arc::clone(active))
    }
}

impl Drop for ConnectionSlot {
    fn drop(&mut self) {
        self.0.fetch_sub(1, Ordering::SeqCst);
    }
}

/// Runs `handler` for each connection on its own thread, at most [`MAX_CONNECTIONS`] at once.
fn serve_connections<H>(
    incoming: impl Iterator<Item = std::io::Result<TcpStream>>,
    handler: H,
) -> std::io::Result<()>
where
    H: Fn(&mut TcpStream) + Send + Sync + 'static,
{
    let handler = Arc::new(handler);
    let active = Arc::new(AtomicUsize::new(0));
    // Whether the previous accept failed too, so that a lasting failure is logged only once.
    let mut failing = false;
    for connection in incoming {
        match connection {
            Ok(mut stream) => {
                failing = false;
                // Only this thread increments the counter, so checking first and adding later
                // cannot exceed the limit.
                if active.load(Ordering::SeqCst) >= MAX_CONNECTIONS {
                    let reply = handlers::error_reply(429, "busy", "too many open connections");
                    let _ = write_response(&mut stream, None, &reply);
                    continue;
                }
                let slot = ConnectionSlot::new(&active);
                let handler = Arc::clone(&handler);
                let thread = std::thread::Builder::new().spawn(move || {
                    let _slot = slot;
                    handler(&mut stream);
                });
                // Without a thread the closure is dropped, which closes the connection and
                // frees the slot.
                if let Err(error) = thread {
                    eprintln!("cannot start a connection thread: {error}");
                }
            }
            Err(error) if error.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(error) => {
                if !failing {
                    eprintln!("cannot accept connections, retrying: {error}");
                }
                failing = true;
                std::thread::sleep(ACCEPT_RETRY);
            }
        }
    }
    Ok(())
}

/// A connection with one deadline for everything read from or written to it.
///
/// A socket timeout alone applies to each call, so a client that sends a byte at a time could
/// hold its connection for hours.
struct TimedStream<'a> {
    /// The connection.
    stream: &'a mut TcpStream,
    /// When reads and writes start to fail.
    deadline: Instant,
}

impl<'a> TimedStream<'a> {
    /// Starts the clock.
    fn new(stream: &'a mut TcpStream, limit: Duration) -> Self {
        TimedStream {
            stream,
            deadline: Instant::now() + limit,
        }
    }

    /// The time left, which is the timeout for the next call.
    fn remaining(&self) -> std::io::Result<Duration> {
        let left = self.deadline.saturating_duration_since(Instant::now());
        if left.is_zero() {
            Err(std::io::ErrorKind::TimedOut.into())
        } else {
            Ok(left)
        }
    }
}

impl Read for TimedStream<'_> {
    fn read(&mut self, buffer: &mut [u8]) -> std::io::Result<usize> {
        self.stream.set_read_timeout(Some(self.remaining()?))?;
        self.stream.read(buffer)
    }
}

impl Write for TimedStream<'_> {
    fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
        self.stream.set_write_timeout(Some(self.remaining()?))?;
        self.stream.write(bytes)
    }

    fn flush(&mut self) -> std::io::Result<()> {
        self.stream.flush()
    }
}

/// Reads one request and writes one reply. A client that connects without sending anything gets
/// no reply. `limit` applies once to reading the request and again to writing the reply, but not
/// to the work between them.
fn handle_connection(
    state: &AppState,
    stream: &mut TcpStream,
    limit: Duration,
) -> std::io::Result<()> {
    let (reply, cors) = match read_request(&mut TimedStream::new(stream, limit)) {
        Ok(Some(request)) => {
            let origin = request.headers.get("origin").map(String::as_str);
            let cors = state.config.allowed_origins.header_for(origin);
            let reply = handle_request(state, &request, cors.is_some());
            (reply, cors.map(str::to_string))
        }
        Ok(None) => return Ok(()),
        Err(ReadFailure::BadRequest(message)) => {
            (handlers::error_reply(400, "invalid_request", message), None)
        }
        Err(ReadFailure::TooLarge) => (
            handlers::error_reply(
                413,
                "payload_too_large",
                &format!("request body must not exceed {MAX_BODY_BYTES} bytes"),
            ),
            None,
        ),
    };
    write_response(
        &mut TimedStream::new(stream, limit),
        cors.as_deref(),
        &reply,
    )
}

/// Produces the reply for a request. `cors` says whether its origin is allowed.
fn handle_request(state: &AppState, request: &HttpRequest, cors: bool) -> Reply {
    // Browsers send preflights without credentials, so they are answered before authentication.
    if request.method == "OPTIONS" && cors && handlers::is_route(&request.path) {
        return Reply {
            status: 204,
            body: String::new(),
        };
    }
    match handlers::route(state, request) {
        Ok(reply) => reply,
        Err(error) => handlers::error_reply(error.status, error.code, &error.message),
    }
}

/// Writes status, headers and body. `cors` is the allowed origin to announce.
fn write_response(
    stream: &mut impl Write,
    cors: Option<&str>,
    reply: &Reply,
) -> std::io::Result<()> {
    let mut head = format!(
        "HTTP/1.1 {} {}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n",
        reply.status,
        reason(reply.status),
        reply.body.len()
    );
    if let Some(origin_header) = cors {
        // Access-Control-Allow-Credentials is never sent: keys travel in Authorization, not cookies.
        head.push_str(&format!("Access-Control-Allow-Origin: {origin_header}\r\n"));
        head.push_str("Access-Control-Allow-Methods: GET, POST, OPTIONS\r\n");
        head.push_str("Access-Control-Allow-Headers: Authorization, Content-Type\r\n");
    }
    // The answer depends on the origin, so caches must keep one copy for each.
    head.push_str("Vary: Origin\r\n");
    if reply.status == 401 {
        head.push_str("WWW-Authenticate: Bearer\r\n");
    }
    head.push_str("\r\n");
    stream.write_all(head.as_bytes())?;
    stream.write_all(reply.body.as_bytes())
}

/// Position of the blank line that ends the headers.
fn find_header_end(bytes: &[u8]) -> Option<usize> {
    bytes.windows(4).position(|window| window == b"\r\n\r\n")
}

/// Reads and checks one request. Returns `None` if the client closed the connection without
/// sending anything.
///
/// The parser supports just what the API needs and refuses everything ambiguous, such as
/// duplicate headers or chunked bodies.
fn read_request(stream: &mut impl Read) -> Result<Option<HttpRequest>, ReadFailure> {
    let mut raw = Vec::new();
    let mut buffer = [0u8; 4096];
    let header_end = loop {
        if let Some(position) = find_header_end(&raw) {
            break position;
        }
        if raw.len() > MAX_HEADER_BYTES {
            return Err(ReadFailure::BadRequest("request headers too large"));
        }
        match stream.read(&mut buffer) {
            Ok(0) if raw.is_empty() => return Ok(None),
            Ok(0) => return Err(ReadFailure::BadRequest("incomplete request headers")),
            Ok(count) => raw.extend_from_slice(&buffer[..count]),
            Err(error) if error.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(_) => return Err(ReadFailure::BadRequest("failed to read request")),
        }
    };
    // The last read may have brought the end of the headers and exceeded the limit too.
    if header_end > MAX_HEADER_BYTES {
        return Err(ReadFailure::BadRequest("request headers too large"));
    }
    let head = std::str::from_utf8(&raw[..header_end])
        .map_err(|_| ReadFailure::BadRequest("request headers are not UTF-8"))?;
    let mut lines = head.split("\r\n");
    let request_line = lines
        .next()
        .ok_or(ReadFailure::BadRequest("missing request line"))?;
    let mut parts = request_line.split_whitespace();
    let method = parts
        .next()
        .ok_or(ReadFailure::BadRequest("missing method"))?
        .to_string();
    let target = parts
        .next()
        .ok_or(ReadFailure::BadRequest("missing path"))?;
    let version = parts
        .next()
        .ok_or(ReadFailure::BadRequest("missing HTTP version"))?;
    if parts.next().is_some() || !version.starts_with("HTTP/1.") {
        return Err(ReadFailure::BadRequest("malformed request line"));
    }
    if !matches!(method.as_str(), "GET" | "POST" | "OPTIONS") {
        return Err(ReadFailure::BadRequest("unsupported HTTP method"));
    }
    let path = target.split('?').next().unwrap_or(target).to_string();
    if !path.starts_with('/') || path.len() > 128 || path.chars().any(|c| c.is_control()) {
        return Err(ReadFailure::BadRequest("invalid request path"));
    }
    let mut headers = BTreeMap::new();
    for line in lines {
        let (name, value) = line
            .split_once(':')
            .ok_or(ReadFailure::BadRequest("malformed header"))?;
        let name = name.trim().to_ascii_lowercase();
        if name.is_empty() || !name.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-') {
            return Err(ReadFailure::BadRequest("invalid header name"));
        }
        let value = value.trim().to_string();
        if headers.insert(name, value).is_some() {
            return Err(ReadFailure::BadRequest("duplicate header"));
        }
    }
    if headers.contains_key("transfer-encoding") {
        return Err(ReadFailure::BadRequest(
            "Transfer-Encoding is not supported",
        ));
    }
    let content_length = match headers.get("content-length") {
        Some(value) => value
            .parse::<usize>()
            .map_err(|_| ReadFailure::BadRequest("invalid Content-Length"))?,
        None => 0,
    };
    // Read a slightly oversized body completely before refusing it. Closing with unread data
    // would reset the connection, and the client might never see the reply. Far larger bodies
    // are refused at once.
    let too_large = content_length > MAX_BODY_BYTES;
    if too_large && content_length > MAX_BODY_BYTES + 8192 {
        return Err(ReadFailure::TooLarge);
    }
    let mut body = raw[header_end + 4..].to_vec();
    if body.len() > content_length {
        return Err(ReadFailure::BadRequest(
            "request body exceeds Content-Length",
        ));
    }
    while body.len() < content_length {
        match stream.read(&mut buffer) {
            Ok(0) => return Err(ReadFailure::BadRequest("incomplete request body")),
            Ok(count) => body.extend_from_slice(&buffer[..count]),
            Err(error) if error.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(_) => return Err(ReadFailure::BadRequest("failed to read request body")),
        }
    }
    if too_large {
        return Err(ReadFailure::TooLarge);
    }
    body.truncate(content_length);
    Ok(Some(HttpRequest {
        method,
        path,
        headers,
        body,
    }))
}

/// The reason phrase for each status in use.
fn reason(status: u16) -> &'static str {
    match status {
        200 => "OK",
        204 => "No Content",
        400 => "Bad Request",
        401 => "Unauthorized",
        404 => "Not Found",
        405 => "Method Not Allowed",
        413 => "Payload Too Large",
        415 => "Unsupported Media Type",
        422 => "Unprocessable Entity",
        429 => "Too Many Requests",
        500 => "Internal Server Error",
        504 => "Gateway Timeout",
        _ => "Error",
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::mpsc;

    /// The two ends of a new local connection: client and server.
    fn connection() -> (TcpStream, TcpStream) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let client = TcpStream::connect(listener.local_addr().unwrap()).unwrap();
        client
            .set_read_timeout(Some(Duration::from_secs(10)))
            .unwrap();
        (client, listener.accept().unwrap().0)
    }

    /// Everything the server sends until it closes the connection.
    fn response(client: &mut TcpStream) -> String {
        let mut text = String::new();
        client.read_to_string(&mut text).unwrap();
        text
    }

    /// A failed accept, such as too many open files, passes; the next client must be served.
    #[test]
    fn a_failed_accept_does_not_end_the_server() {
        let (mut client, server) = connection();
        let failure = std::io::Error::other("too many open files");
        let result = serve_connections([Err(failure), Ok(server)].into_iter(), |stream| {
            stream.write_all(b"served").unwrap();
        });
        assert!(result.is_ok(), "{result:?}");
        assert_eq!(response(&mut client), "served");
    }

    /// A handler that panics must give its place back, or the server fills up for good.
    #[test]
    fn a_panicking_handler_frees_its_connection_slot() {
        let (sender, incoming) = mpsc::channel();
        let served = Arc::new(AtomicUsize::new(0));
        let server = std::thread::spawn(move || {
            serve_connections(incoming.into_iter(), move |stream| {
                if served.fetch_add(1, Ordering::SeqCst) < MAX_CONNECTIONS {
                    // Unlike `panic!`, this unwinds without printing a message.
                    std::panic::resume_unwind(Box::new("handler failed"));
                }
                stream.write_all(b"served").unwrap();
            })
        });
        let mut last = String::new();
        for _ in 0..=MAX_CONNECTIONS {
            let (mut client, connection) = connection();
            sender.send(Ok(connection)).unwrap();
            last = response(&mut client);
        }
        assert_eq!(last, "served");
        drop(sender);
        server.join().unwrap().unwrap();
    }

    /// A client that keeps sending single bytes must not hold its connection beyond the limit,
    /// neither in the headers nor in the body.
    #[test]
    fn a_trickling_client_is_cut_off() {
        let limit = Duration::from_millis(300);
        for start in [
            "GET /v1/health HTTP/1.1\r\nX-Slow: ",
            "POST /v1/state HTTP/1.1\r\nContent-Length: 1000\r\n\r\n",
        ] {
            let (mut client, mut server) = connection();
            client.write_all(start.as_bytes()).unwrap();
            let mut writer = client.try_clone().unwrap();
            let trickle = std::thread::spawn(move || {
                // Three seconds in all, unless the server hangs up first.
                for _ in 0..60 {
                    if writer.write_all(b"x").is_err() {
                        break;
                    }
                    std::thread::sleep(Duration::from_millis(50));
                }
                let _ = writer.shutdown(std::net::Shutdown::Write);
            });
            let state = AppState {
                searches: SearchGate::new(1),
                config: Config::default(),
            };
            let started = Instant::now();
            let _ = handle_connection(&state, &mut server, limit);
            let elapsed = started.elapsed();
            drop(server);
            trickle.join().unwrap();
            assert!(elapsed >= limit, "{start:?} was cut off after {elapsed:?}");
            assert!(elapsed < limit * 5, "{start:?} held for {elapsed:?}");
        }
    }
}
