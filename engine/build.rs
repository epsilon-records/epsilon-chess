// Records compiler, target, git commit, and enabled features for UCI `compiler` and `audit`.
use std::process::Command;

fn git_output(args: &[&str]) -> Option<String> {
    Command::new("git")
        .args(args)
        .output()
        .ok()
        .filter(|o| o.status.success())
        .and_then(|o| String::from_utf8(o.stdout).ok())
        .map(|s| s.trim().to_string())
}

fn main() {
    let rustc = std::env::var("RUSTC").unwrap_or_else(|_| "rustc".into());
    let version = Command::new(rustc)
        .arg("-V")
        .output()
        .ok()
        .and_then(|o| String::from_utf8(o.stdout).ok())
        .unwrap_or_else(|| "unknown".into());

    let commit = std::env::var("EPSILON_GIT_HASH")
        .ok()
        .filter(|s| !s.trim().is_empty())
        .or_else(|| git_output(&["rev-parse", "HEAD"]))
        .unwrap_or_else(|| "unknown".into());

    let dirty = git_output(&["status", "--porcelain", "--untracked-files=no"])
        .map(|s| !s.is_empty())
        .map(|d| if d { "true" } else { "false" })
        .unwrap_or("unknown");

    let mut features: Vec<String> = std::env::vars()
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
            println!("cargo:rerun-if-changed={head_path}");
        }
    }

    if let Some(reference) = git_output(&["symbolic-ref", "-q", "HEAD"]) {
        if let Some(path) = git_output(&["rev-parse", "--git-path", &reference]) {
            println!("cargo:rerun-if-changed={path}");
        }
    }
    for path in ["src", "data", "Cargo.toml", "Cargo.lock"] {
        println!("cargo:rerun-if-changed={path}");
    }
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
