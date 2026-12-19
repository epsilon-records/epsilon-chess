"""Destructive gameplay smoke test for disposable GitHub-hosted Mac runners only."""
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import time

BUILD = Path("build").resolve()
NORMAL = ()
FALLBACK = ("--swiftui",)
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
    run(HOST, *args, "--tree", tree, "--snap", BUILD / f"{name}.png")
    if "e4  e5" not in tree.read_text() or not (BUILD / f"{name}.png").stat().st_size:
        raise RuntimeError(f"Opening missing in {name} render")


def check_practice_layout(tree):
    if tree["viewport"] != [1024, 640]:
        raise RuntimeError("Expected the minimum 1024 × 640 Rune window")
    keyed = {item["key"]: item for item in tree["elements"] if "key" in item}
    if "Offline voice" not in keyed["game-header"]["text"]:
        raise RuntimeError("The active practice voice is missing")
    if abs(keyed["First"]["rect"][0] - keyed["a8"]["rect"][0]) > 1:
        raise RuntimeError("History navigation is off the board edge")
    for key in ("game-header", "move-legend", "feedback", "Silence"):
        x, y, width, height = keyed[key]["rect"]
        if min(x, y) < 0 or min(width, height) <= 0 or x + width > 1024 or y + height > 640:
            raise RuntimeError(f"Clipped Rune element {key}")
    _, top, _, height = keyed["feedback"]["rect"]
    _, y, _, _ = keyed["displayed-position"]["rect"]
    if not top <= y < top + height:
        raise RuntimeError("Displayed position is outside the initial feedback viewport")


def check_owner(owner, contender, *, rune):
    print("Launching", "Rune" if rune else "SwiftUI", flush=True)
    initial = saved()
    trace = tempfile.TemporaryFile()
    process = subprocess.Popen([HOST, *owner], stderr=trace,
                               env=dict(os.environ, DYLD_PRINT_LIBRARIES="1"))
    try:
        time.sleep(7)
        if process.poll() is not None:
            raise RuntimeError(f"Window process exited with {process.returncode}")
        run("swift", "-e", """
            import CoreGraphics
            let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as! [[String:Any]]
            precondition(windows.contains { ($0["kCGWindowOwnerPID"] as? Int) == Int(CommandLine.arguments[1]) && ($0["kCGWindowLayer"] as? Int) == 0 })
        """, str(process.pid))
        # Check the actual UI choice without relying on window titles.
        libraries = os.pread(trace.fileno(), os.fstat(trace.fileno()).st_size, 0)
        loaded = b"libepsilon_desktop.dylib" in libraries
        if loaded != rune:
            raise RuntimeError("Unexpected Rune library loading for " + str(owner))
        before = saved()
        if not 0 < before["whiteSeconds"] < initial["whiteSeconds"]:
            raise RuntimeError("The owner did not resume White's clock")
        run(HOST, *contender, expected=75)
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
        trace.close()


if __name__ == "__main__":
    if os.getenv("CHECK_RUNNER") != "github-hosted" or os.getenv("RUNNER_OS") != "macOS":
        raise SystemExit("Requires a disposable hosted Mac")
    with tempfile.TemporaryDirectory(prefix="Relocated chess ") as relocated:
        run("ditto", "-x", "-k", BUILD / "EpsilonChess.zip", relocated)
        HOST = Path(relocated) / "Epsilon Chess.app/Contents/MacOS/EpsilonChess"
        scripted = "--windows-only" not in sys.argv
        if scripted:
            run("defaults", "write", DOMAIN, "desktopInterface", "-string", "rune")
            render("rune", "--script", "desktop/gameplay.json", "--at", "1.5")
            game = saved()
        else:
            # Regular release packages deliberately omit CLI automation.
            game = dict(version=2, moves=["e2e4", "e7e5"], humanColor=0, isLocalTwoPlayer=True)
        # A ticking persisted clock proves each UI restored the opening.
        game.update(timeControlMinutes=5, timeControlIncrement=2,
                    whiteSeconds=300, blackSeconds=297)
        run("defaults", "write", DOMAIN, "savedCurrentGame", "-data", json.dumps(game).encode().hex())
        if scripted:
            run("defaults", "delete", DOMAIN, "desktopInterface")
        check_owner(NORMAL, FALLBACK, rune=False)
        run("defaults", "write", DOMAIN, "desktopInterface", "-string", "rune")
        check_owner(NORMAL, FALLBACK, rune=True)
        check_owner(FALLBACK, NORMAL, rune=False)
        if scripted:
            render("restored")
        saved()
        if scripted:
            # Run after the two-move handoff checks so those clocks stay reproducible.
            render("feedback", "--script", "desktop/feedback.json", "--at", "3.1")
            tree = (BUILD / "feedback.json").read_text()
            for label in ("White took", "Black took", "Brilliant", "Blunder", "Nxe5"):
                if label not in tree:
                    raise RuntimeError(f"Rune feedback is missing {label}")

            # Restore on the human turn so the mode is visible without speaking
            # old moves, launching a search or contacting a provider.
            practice = dict(version=2, moves=["e2e4", "e7e5"], humanColor=0, isLocalTwoPlayer=False)
            run("defaults", "write", DOMAIN, "savedCurrentGame", "-data", json.dumps(practice).encode().hex())
            render("practice")
            check_practice_layout(json.loads((BUILD / "practice.json").read_text()))
