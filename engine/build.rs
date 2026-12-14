// Records the compiler and target for the UCI `compiler` command.
fn main() {
    let rustc = std::env::var("RUSTC").unwrap_or_else(|_| "rustc".into());
    let version = std::process::Command::new(rustc)
        .arg("-V")
        .output()
        .ok()
        .and_then(|o| String::from_utf8(o.stdout).ok())
        .unwrap_or_else(|| "unknown".into());
    println!("cargo:rustc-env=EPSILON_RUSTC={}", version.trim());
    println!("cargo:rustc-env=EPSILON_TARGET={}", std::env::var("TARGET").unwrap_or_default());
    println!("cargo:rustc-env=EPSILON_PROFILE={}", std::env::var("PROFILE").unwrap_or_default());
    println!("cargo:rerun-if-changed=build.rs");
}
