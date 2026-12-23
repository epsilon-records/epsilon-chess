use std::net::TcpListener;
use std::process::ExitCode;

use epsilon_api::{serve, Config};

fn help() -> &'static str {
    "Usage: epsilon-api [OPTIONS]

Serve the stateless Epsilon Chess REST API (OpenAPI 3.1, /v1).

Options:
  --bind ADDR              Bind address (default: 127.0.0.1:8787)
  --max-searches N         Concurrent search cap, 1..=64 (default: 2)
  --cors-origin ORIGIN     Allowed CORS origin, or * (default: disabled)
  --request-timeout-ms MS  Search request timeout, 100..=600000 (default: 35000)
  --version                Print the package version
  --help                   Show this help

Environment variables (flags take precedence):
  EPSILON_API_BIND, EPSILON_API_MAX_SEARCHES, EPSILON_API_CORS_ORIGIN,
  EPSILON_API_REQUEST_TIMEOUT_MS"
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.iter().any(|a| a == "--help" || a == "-h") {
        println!("{}", help());
        return ExitCode::SUCCESS;
    }
    if args.iter().any(|a| a == "--version" || a == "-V") {
        println!("{}", env!("CARGO_PKG_VERSION"));
        return ExitCode::SUCCESS;
    }
    let config = match Config::from_env_and_args(&args) {
        Ok(config) => config,
        Err(error) => {
            eprintln!("{error}\n\n{}", help());
            return ExitCode::from(2);
        }
    };
    let listener = match TcpListener::bind(&config.bind) {
        Ok(listener) => listener,
        Err(error) => {
            eprintln!("failed to bind {}: {error}", config.bind);
            return ExitCode::from(1);
        }
    };
    eprintln!("epsilon-api listening on http://{}", config.bind);
    if let Err(error) = serve(listener, config) {
        eprintln!("server error: {error}");
        return ExitCode::from(1);
    }
    ExitCode::SUCCESS
}
