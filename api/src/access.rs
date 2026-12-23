//! Optional bearer authentication and the browser origin allowlist.

use std::ffi::OsString;
use std::fmt;

pub const DEFAULT_ALLOWED_ORIGINS: &str =
    "https://epsilonchess.org,http://localhost:*,http://127.0.0.1:*";
pub const MAX_API_KEY_BYTES: usize = 512;

/// The key required by protected routes. It is never printed, including by `Debug`.
#[derive(Clone)]
pub struct ApiKey(String);

impl ApiKey {
    pub fn new(key: &str) -> Result<Self, String> {
        let usable = (1..=MAX_API_KEY_BYTES).contains(&key.len())
            && key.bytes().all(|b| b.is_ascii_graphic());
        if usable {
            Ok(ApiKey(key.to_string()))
        } else {
            Err(format!(
                "EPSILON_API_KEY must be 1..={MAX_API_KEY_BYTES} printable ASCII characters \
                 without spaces; unset it to disable authentication"
            ))
        }
    }

    /// Fails instead of silently disabling authentication when the variable is unusable.
    pub(crate) fn from_env(value: Option<OsString>) -> Result<Option<Self>, String> {
        value
            .map(|key| ApiKey::new(key.to_str().unwrap_or("")))
            .transpose()
    }

    /// Check an `Authorization` header without stopping at the first differing byte.
    pub(crate) fn accepts(&self, authorization: Option<&str>) -> bool {
        let Some((scheme, token)) = authorization.and_then(|value| value.split_once(' ')) else {
            return false;
        };
        let (token, key) = (token.trim().as_bytes(), self.0.as_bytes());
        let difference = key
            .iter()
            .enumerate()
            .fold(token.len() ^ key.len(), |acc, (i, byte)| {
                acc | usize::from(byte ^ token.get(i).copied().unwrap_or(0))
            });
        scheme.eq_ignore_ascii_case("bearer") && std::hint::black_box(difference) == 0
    }
}

impl fmt::Debug for ApiKey {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("ApiKey([redacted])")
    }
}

/// Browser origins that may read responses: exact origins, loopback origins with any
/// port (`http://localhost:*`), or `*`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AllowedOrigins(Vec<String>);

impl Default for AllowedOrigins {
    fn default() -> Self {
        Self::parse(DEFAULT_ALLOWED_ORIGINS).expect("default origins are valid")
    }
}

impl AllowedOrigins {
    /// Parse a comma-separated list. `none` disables CORS.
    pub fn parse(list: &str) -> Result<Self, String> {
        if list.trim() == "none" {
            return Ok(AllowedOrigins(Vec::new()));
        }
        list.split(',')
            .map(|entry| {
                let entry = entry.trim();
                if entry == "*" || valid_origin(entry) {
                    Ok(entry.to_string())
                } else {
                    Err(format!(
                        "invalid allowed origin {entry:?}; use scheme://host[:port], \
                         http://localhost:*, http://127.0.0.1:*, * or none"
                    ))
                }
            })
            .collect::<Result<_, _>>()
            .map(AllowedOrigins)
    }

    pub fn allows_any(&self) -> bool {
        self.0.iter().any(|entry| entry == "*")
    }

    /// The `Access-Control-Allow-Origin` value for a request, if its origin is allowed.
    pub(crate) fn header_for<'a>(&self, origin: Option<&'a str>) -> Option<&'a str> {
        if self.allows_any() {
            return Some("*");
        }
        origin.filter(|origin| self.0.iter().any(|entry| matches(entry, origin)))
    }
}

fn is_port(text: &str) -> bool {
    text.bytes().all(|b| b.is_ascii_digit()) && text.parse::<u16>().is_ok()
}

fn matches(entry: &str, origin: &str) -> bool {
    match entry.strip_suffix(":*") {
        Some(base) => origin
            .strip_prefix(base)
            .is_some_and(|rest| rest.is_empty() || rest.strip_prefix(':').is_some_and(is_port)),
        None => entry == origin,
    }
}

fn valid_origin(entry: &str) -> bool {
    if matches!(entry, "http://localhost:*" | "http://127.0.0.1:*") {
        return true;
    }
    let Some(authority) = entry
        .strip_prefix("https://")
        .or_else(|| entry.strip_prefix("http://"))
    else {
        return false;
    };
    // Browsers send lowercase origins, so an uppercase entry could never match.
    let host = |text: &str| {
        !text.is_empty()
            && text
                .bytes()
                .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b"-._".contains(&b))
    };
    match authority.rsplit_once(':') {
        Some((name, port)) => host(name) && is_port(port),
        None => host(authority),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn origins_match_exactly_or_by_loopback_port() {
        let origins = AllowedOrigins::default();
        for origin in [
            "https://epsilonchess.org",
            "http://localhost",
            "http://localhost:8000",
            "http://127.0.0.1:3000",
        ] {
            assert_eq!(origins.header_for(Some(origin)), Some(origin));
        }
        for origin in [
            "null",
            "https://epsilonchess.org.evil.test",
            "http://epsilonchess.org",
            "http://localhost.evil.test",
            "http://localhost:80.evil.test",
            "http://localhost:",
            "http://localhost:+80",
            "http://localhost:99999",
            "http://127.0.0.10:80",
            "https://localhost:8000",
        ] {
            assert_eq!(origins.header_for(Some(origin)), None, "{origin}");
        }
        assert_eq!(origins.header_for(None), None);
    }

    #[test]
    fn origin_lists_are_validated() {
        let list = AllowedOrigins::parse("https://a.test, http://b.test:81").unwrap();
        assert!(list.header_for(Some("http://b.test:81")).is_some());
        assert!(list.header_for(Some("http://localhost:1")).is_none());
        let none = AllowedOrigins::parse("none").unwrap();
        assert_eq!(none.header_for(Some("http://localhost:1")), None);
        for bad in [
            "",
            "null",
            "https://",
            "https://a.test/",
            "https://A.test",
            "https://a.test:*",
            "https://*.a.test",
            "https://a.test,,https://b.test",
            "https://user@a.test",
            "https://a.test\r\nX: y",
        ] {
            assert!(AllowedOrigins::parse(bad).is_err(), "{bad:?}");
        }
    }

    #[test]
    fn keys_are_validated_compared_whole_and_redacted() {
        let key = ApiKey::new("test-key").unwrap();
        assert!(key.accepts(Some("Bearer test-key")));
        assert!(key.accepts(Some("bearer  test-key")));
        for bad in [
            "",
            "Bearer",
            "Bearer ",
            "Bearer test-ke",
            "Bearer test-key2",
            "Bearer Test-key",
            "Basic test-key",
            "test-key",
        ] {
            assert!(!key.accepts(Some(bad)), "{bad:?}");
        }
        assert!(!key.accepts(None));
        assert!(!format!("{key:?}").contains("test-key"));

        assert!(ApiKey::from_env(None).unwrap().is_none());
        for bad in ["", " ", "two words", "caf\u{e9}"] {
            assert!(ApiKey::from_env(Some(bad.into())).is_err(), "{bad:?}");
        }
        assert!(ApiKey::new(&"k".repeat(MAX_API_KEY_BYTES + 1)).is_err());
    }
}
