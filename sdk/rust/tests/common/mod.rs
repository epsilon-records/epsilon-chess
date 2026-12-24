//! Offline helpers: the committed contract, samples derived from it and a stub server.
// Each test file compiles this module separately and uses only a part of it.
#![allow(dead_code)]

use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpListener;
use std::path::Path;
use std::sync::{Arc, Mutex};

use serde_json::{json, Map, Value};

/// `api/openapi.json`; `scripts/check_openapi.py` keeps it identical to the YAML.
pub fn spec() -> Value {
    let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../api/openapi.json");
    serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap()
}

/// Builds example values for a JSON schema.
///
/// Together they use every property, enum value, bound and null in the schema. The first is a
/// complete base value; the others change one thing each, which keeps their number small. Only
/// the schema features that the contract uses are supported.
pub fn samples(spec: &Value, schema: &Value) -> Vec<Value> {
    if let Some(reference) = schema["$ref"].as_str() {
        // A reference looks like `#/components/schemas/Move`; without the `#` it is a JSON
        // pointer.
        return samples(spec, spec.pointer(&reference[1..]).unwrap());
    }
    if let Some(parts) = schema["allOf"].as_array() {
        assert_eq!(parts.len(), 1, "extend samples() for this allOf");
        return samples(spec, &parts[0]);
    }
    if let Some(parts) = schema["oneOf"].as_array() {
        // Put the non-null value first so that it is part of every base object.
        return parts
            .iter()
            .rev()
            .flat_map(|part| samples(spec, part))
            .collect();
    }
    if let Some(value) = schema.get("const") {
        return vec![value.clone()];
    }
    if let Some(values) = schema["enum"].as_array() {
        return values.clone();
    }
    // A list of types, such as string or null: treat each one as a schema of its own.
    if let Some(types) = schema["type"].as_array() {
        let of = |kind: &Value| {
            let mut schema = schema.clone();
            schema["type"] = kind.clone();
            samples(spec, &schema)
        };
        return types.iter().flat_map(of).collect();
    }
    match schema["type"].as_str().expect("schema type") {
        "null" => vec![Value::Null],
        "boolean" => vec![json!(true), json!(false)],
        "string" => vec![json!("text")],
        // Without a bound in the contract, use values beyond the range of an `i16`.
        "integer" => vec![
            schema.get("minimum").cloned().unwrap_or(json!(-40_000)),
            schema.get("maximum").cloned().unwrap_or(json!(40_000)),
        ],
        "array" => {
            let count = schema["minItems"].as_u64().unwrap_or(1) as usize;
            let items = samples(spec, &schema["items"]);
            items
                .into_iter()
                .map(|item| json!(vec![item; count]))
                .collect()
        }
        "object" => {
            let empty = Map::new();
            let properties = schema["properties"].as_object().unwrap_or(&empty);
            let required = schema["required"].as_array().cloned().unwrap_or_default();
            let mut base = Map::new();
            // Properties to change in the base object: `Some` sets another value, `None` leaves
            // out an optional property.
            let mut variants = Vec::new();
            for (name, property) in properties {
                let mut values = samples(spec, property).into_iter();
                base.insert(name.clone(), values.next().unwrap());
                variants.extend(values.map(|value| (name, Some(value))));
                if !required.contains(&json!(name)) {
                    variants.push((name, None));
                }
            }
            let mut objects = vec![Value::Object(base.clone())];
            for (name, value) in variants {
                let mut object = base.clone();
                match value {
                    Some(value) => object.insert(name.clone(), value),
                    None => object.remove(name),
                };
                objects.push(Value::Object(object));
            }
            objects
        }
        other => panic!("unsupported schema type {other}"),
    }
}

/// A reference to a named schema of the contract.
pub fn schema(name: &str) -> Value {
    json!({ "$ref": format!("#/components/schemas/{name}") })
}

/// A request as the stub received it.
#[derive(Clone, Debug)]
pub struct Recorded {
    /// HTTP method.
    pub method: String,
    /// Request path.
    pub path: String,
    /// Headers in order, with names in lower case.
    pub headers: Vec<(String, String)>,
    /// Raw body.
    pub body: Vec<u8>,
}

impl Recorded {
    /// All values of a header. A list, so that tests can notice duplicates.
    pub fn header(&self, name: &str) -> Vec<&str> {
        let matching = self.headers.iter().filter(|(key, _)| key == name);
        matching.map(|(_, value)| value.as_str()).collect()
    }
}

/// Local HTTP stub answering every request with `respond(request) -> (status, body)`.
pub struct Stub {
    /// Address to give to the client.
    pub url: String,
    /// Log of all requests, shared with the server thread.
    requests: Arc<Mutex<Vec<Recorded>>>,
}

impl Stub {
    /// Starts the server on a free port. Its thread ends with the test process.
    pub fn new(respond: impl Fn(&Recorded) -> (u16, String) + Send + 'static) -> Self {
        // Port 0 lets the system choose, so parallel tests do not collide.
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let requests = Arc::new(Mutex::new(Vec::new()));
        let log = Arc::clone(&requests);
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let mut stream = stream.unwrap();
                let mut reader = BufReader::new(stream.try_clone().unwrap());
                let mut line = String::new();
                reader.read_line(&mut line).unwrap();
                let mut start = line.split_whitespace().map(str::to_string);
                let (method, path) = (start.next().unwrap(), start.next().unwrap());
                let mut headers = Vec::new();
                // Header lines up to the empty line, the only one without a colon.
                loop {
                    let mut line = String::new();
                    reader.read_line(&mut line).unwrap();
                    let Some((name, value)) = line.split_once(':') else {
                        break;
                    };
                    headers.push((name.to_ascii_lowercase(), value.trim().to_string()));
                }
                let length = headers.iter().find(|(name, _)| name == "content-length");
                let length = length.map_or(0, |(_, value)| value.parse().unwrap());
                let mut body = vec![0; length];
                reader.read_exact(&mut body).unwrap();
                let request = Recorded {
                    method,
                    path,
                    headers,
                    body,
                };
                let (status, reply) = respond(&request);
                log.lock().unwrap().push(request);
                // The `Location` header is always sent. It only matters for redirect statuses,
                // where it would expose a client that follows them.
                let head = format!(
                    "HTTP/1.1 {status} Status\r\nContent-Length: {}\r\nLocation: /elsewhere\r\nConnection: close\r\n\r\n",
                    reply.len()
                );
                // The client may hang up early, for example on an oversized body.
                let _ = stream.write_all(head.as_bytes());
                let _ = stream.write_all(reply.as_bytes());
            }
        });
        Stub { url, requests }
    }

    /// A stub that always gives the same answer.
    pub fn fixed(status: u16, body: impl Into<String>) -> Self {
        let body = body.into();
        Self::new(move |_| (status, body.clone()))
    }

    /// The requests received so far.
    pub fn requests(&self) -> Vec<Recorded> {
        self.requests.lock().unwrap().clone()
    }
}
