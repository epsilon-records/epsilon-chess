"""Classify the full PR merge diff. Anything outside the allowlists gets full CI."""
import os
import subprocess


def classify(paths):
    if not paths:
        return True, True, True
    mac = rust = matches = False
    for path in paths:
        if path.startswith("docs/releases/"):
            return True, True, True
        if (path.startswith(("public/", "docs/")) or path in {
                "README.md", "LICENSE", "SPEC.md", "AGENTS.md", "netlify.toml",
                "scripts/check-site.mjs", ".github/workflows/site.yml"}):
            continue
        if path.startswith(("engine/tests/", "engine/data/", "engine/src/")) and path not in {
                "engine/src/ffi.rs", "engine/src/lib.rs"}:
            rust = matches = True
        elif path.startswith(("Sources/", "Tests/", "Resources/")):
            mac = True
            # Only known presentation changes can omit the live opponent.
            if path not in {
                "Resources/AppIcon.png", "Sources/EpsilonChessApp/PlayTheme.swift",
                "Sources/EpsilonChessApp/PlayHeader.swift", "Sources/EpsilonChessApp/WindowCapture.swift",
                "Sources/EpsilonChessApp/AnnotationToolbar.swift",
                "Tests/EpsilonChessAppTests/HighlightContrastTests.swift",
                "Tests/EpsilonChessAppTests/SceneRenderTests.swift",
            }:
                matches = True
        else:
            # Includes the bridge, headers, manifests, locks, scripts and CI itself.
            return True, True, True
    return mac, rust, mac and matches


def plan(event, base):
    if event != "pull_request":
        return True, True, True
    # Compare the synthetic merge to its base. Include both sides of renames,
    # avoid the API's file limit and never interpolate contributor paths in shell.
    try:
        if not base or subprocess.check_output(
                ["git", "rev-parse", "HEAD^1"], text=True).strip() != base:
            return True, True, True
        names = subprocess.check_output(
            ["git", "diff", "--no-renames", "--name-only", "-z", base, "HEAD", "--"])
    except subprocess.CalledProcessError:
        return True, True, True
    return classify([os.fsdecode(name) for name in names.split(b"\0") if name])


if __name__ == "__main__":
    mac, rust, matches = plan(os.environ["GITHUB_EVENT_NAME"], os.environ.get("BASE_SHA"))
    print(f"mac={str(mac).lower()}")
    print(f"rust={str(rust).lower()}")
    print(f"matches={str(matches).lower()}")
