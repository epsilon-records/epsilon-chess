"""Destructive gameplay smoke test for disposable GitHub-hosted Mac runners only."""
import json
import os
from pathlib import Path
import plistlib
import subprocess
import time

BUILD = Path("build").resolve()
PREVIEW = BUILD / "Epsilon Chess Rune.app/Contents/MacOS/EpsilonChess"
SHIPPING = BUILD / "Epsilon Chess.app/Contents/MacOS/EpsilonChess"
DOMAIN = "com.epsilonrecords.chess"


def run(*args, expected=0, **kwargs):
    print("Running", args[0], *args[1:2], flush=True)
    result = subprocess.run(args, timeout=60, **kwargs)
    if result.returncode != expected:
        raise RuntimeError(f"{args[0]} returned {result.returncode}, expected {expected}")
    return result.stdout


def saved():
    data = run("defaults", "export", DOMAIN, "-", stdout=subprocess.PIPE)
    store = plistlib.loads(data)
    snapshot = json.loads(store["savedCurrentGame"])
    if snapshot["moves"] != ["e2e4", "e7e5"] or not snapshot["isLocalTwoPlayer"]:
        raise RuntimeError("The opening did not survive the client handoff")
    return snapshot


def render(name, *args):
    tree = BUILD / f"{name}.json"
    run(PREVIEW, *args, "--tree", tree, "--snap", BUILD / f"{name}.png")
    if "e4  e5" not in tree.read_text() or not (BUILD / f"{name}.png").stat().st_size:
        raise RuntimeError(f"Opening missing in {name} render")


def check_owner(owner, contender):
    print("Launching", owner, flush=True)
    initial = saved()
    process = subprocess.Popen([owner])
    try:
        time.sleep(7)
        if process.poll() is not None:
            raise RuntimeError(f"Window process exited with {process.returncode}")
        run("swift", "-e", """
            import CoreGraphics
            let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as! [[String:Any]]
            precondition(windows.contains { ($0["kCGWindowOwnerPID"] as? Int) == Int(CommandLine.arguments[1]) && ($0["kCGWindowLayer"] as? Int) == 0 })
        """, str(process.pid))
        before = saved()
        if not 0 < before["whiteSeconds"] < initial["whiteSeconds"]:
            raise RuntimeError("The owner did not resume White's clock")
        run(contender, expected=75)
        after = saved()
        if (process.poll() is not None or after["whiteSeconds"] > before["whiteSeconds"]
                or after["blackSeconds"] != initial["blackSeconds"]
                or after["timeControlIncrement"] != 2):
            raise RuntimeError("Contender disrupted the current game")
    finally:
        # Simulate a crash. A stale file must not block the next client.
        if process.poll() is None:
            process.kill()
        process.wait(timeout=10)


if __name__ == "__main__":
    if os.getenv("CHECK_RUNNER") != "github-hosted" or os.getenv("RUNNER_OS") != "macOS":
        raise SystemExit("Requires a disposable hosted Mac")
    render("rune", "--script", "desktop/gameplay.json", "--at", "1.5")
    # Add a known clock to the actual opening. A ticking persisted clock
    # proves each window restored the game rather than just opening.
    game = saved()
    game.update(timeControlMinutes=5, timeControlIncrement=2,
                whiteSeconds=300, blackSeconds=297)
    run("defaults", "write", DOMAIN, "savedCurrentGame", "-data", json.dumps(game).encode().hex())
    check_owner(PREVIEW, SHIPPING)
    check_owner(SHIPPING, PREVIEW)
    render("restored")
    saved()
