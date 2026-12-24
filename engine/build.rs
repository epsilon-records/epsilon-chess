//! Build script: records compiler, target, git commit and enabled features as compile-time
//! environment variables, for the UCI `compiler` and `audit` commands.
//!
//! The values let `scripts/audit_classical.py` tie a binary to a commit. Every lookup falls
//! back to `unknown`, because the crate must also build from a source archive without git. The
//! one deliberate failure is an enabled Cargo feature: none has been reviewed for the classical
//! build.

use std::process::Command;

/// Runs git and returns its trimmed standard output, or `None` if git is missing or fails.
fn git_output(args: &[&str]) -> Option<String> {
    Command::new("git")
        .args(args)
        .output()
        .ok()
        .filter(|o| o.status.success())
        .and_then(|o| String::from_utf8(o.stdout).ok())
        .map(|s| s.trim().to_string())
}

/// Emits `cargo:` directives that set the metadata and list what should trigger a rebuild.
///
/// # Panics
///
/// Panics, and so fails the build, if any Cargo feature is enabled.
fn main() {
    // Cargo sets RUSTC to the compiler it will use, which can differ from the one on PATH.
    let rustc = std::env::var("RUSTC").unwrap_or_else(|_| "rustc".into());
    let version = Command::new(rustc)
        .arg("-V")
        .output()
        .ok()
        .and_then(|o| String::from_utf8(o.stdout).ok())
        .unwrap_or_else(|| "unknown".into());

    // CI can pass the commit explicitly, for example when it builds a checkout whose HEAD is a
    // synthetic merge commit.
    let commit = std::env::var("EPSILON_GIT_HASH")
        .ok()
        .filter(|s| !s.trim().is_empty())
        .or_else(|| git_output(&["rev-parse", "HEAD"]))
        .unwrap_or_else(|| "unknown".into());

    let dirty = git_output(&["status", "--porcelain", "--untracked-files=no"])
        // Tracked changes only: untracked files cannot affect the build unless a tracked file
        // refers to them.
        .map(|s| !s.is_empty())
        .map(|d| if d { "true" } else { "false" })
        .unwrap_or("unknown");

    let mut features: Vec<String> = std::env::vars()
        // Cargo exposes each enabled feature as CARGO_FEATURE_<NAME>, upper case with
        // underscores.
        .filter_map(|(k, _)| {
            k.strip_prefix("CARGO_FEATURE_")
                .map(|name| name.to_ascii_lowercase().replace('_', "-"))
        })
        .collect();
    features.sort();
    let features_csv = if features.is_empty() {
        "none".to_string()
    } else {
        features.join(",")
    };

    if let Some(head_path) = git_output(&["rev-parse", "--git-path", "HEAD"]) {
        if std::path::Path::new(&head_path).exists() {
            // Rebuild when HEAD moves to another branch. `--git-path` resolves the real
            // location in linked worktrees, where `.git` is a file rather than a directory.
            println!("cargo:rerun-if-changed={head_path}");
        }
    }

    if let Some(reference) = git_output(&["symbolic-ref", "-q", "HEAD"]) {
        if let Some(path) = git_output(&["rev-parse", "--git-path", &reference]) {
            // Rebuild when the current branch gains a commit. A detached HEAD has no symbolic
            // ref.
            println!("cargo:rerun-if-changed={path}");
        }
    }
    for path in ["src", "data", "Cargo.toml", "Cargo.lock"] {
        println!("cargo:rerun-if-changed={path}");
    }
    // Printing any rerun-if-changed line turns off Cargo's default of watching the whole
    // package, so the inputs are listed here.
    assert!(
        features.is_empty(),
        "Unreviewed engine features: {features_csv}"
    );
    println!("cargo:rustc-env=EPSILON_RUSTC={}", version.trim());
    println!(
        "cargo:rustc-env=EPSILON_TARGET={}",
        std::env::var("TARGET").unwrap_or_default()
    );
    println!(
        "cargo:rustc-env=EPSILON_PROFILE={}",
        std::env::var("PROFILE").unwrap_or_default()
    );
    println!("cargo:rustc-env=EPSILON_GIT_HASH={commit}");
    println!("cargo:rustc-env=EPSILON_GIT_DIRTY={dirty}");
    println!("cargo:rustc-env=EPSILON_CARGO_FEATURES={features_csv}");
    println!("cargo:rustc-env=EPSILON_EVAL_KIND=classical-only");
    println!("cargo:rustc-env=EPSILON_TB_POLICY=none-compiled (optional tb_probe unset)");
    println!("cargo:rerun-if-changed=build.rs");

    println!("cargo:rerun-if-env-changed=EPSILON_GIT_HASH");
}
