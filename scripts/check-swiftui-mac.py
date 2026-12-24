"""Destructive gameplay smoke test for disposable GitHub-hosted Mac runners only."""

import json
import os
import plistlib
import subprocess
import tempfile
import time
from pathlib import Path

BUILD = Path("build").resolve()
DOMAIN = "com.epsilonrecords.chess"


def run(*args, expected=0, **kwargs):
    print("Running", args[0], *args[1:2], flush=True)
    result = subprocess.run(args, timeout=60, **kwargs)
    if result.returncode != expected:
        raise RuntimeError(
            f"{args[0]} returned {result.returncode}, expected {expected}"
        )
    return result.stdout


def saved():
    data = run("defaults", "export", DOMAIN, "-", stdout=subprocess.PIPE)
    store = plistlib.loads(data)
    snapshot = json.loads(store["savedCurrentGame"])
    if snapshot["moves"] != ["e2e4", "e7e5"] or not snapshot["isLocalTwoPlayer"]:
        raise RuntimeError("The opening did not survive the relaunch")
    return snapshot


def check_owner():
    initial = saved()
    trace = tempfile.TemporaryFile()
    process = subprocess.Popen(
        [HOST], stderr=trace, env=dict(os.environ, DYLD_PRINT_LIBRARIES="1")
    )
    try:
        time.sleep(7)
        if process.poll() is not None:
            raise RuntimeError(f"Window process exited with {process.returncode}")
        run(
            "swift",
            "-e",
            """
            import CoreGraphics
            let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as! [[String:Any]]
            precondition(windows.contains { ($0["kCGWindowOwnerPID"] as? Int) == Int(CommandLine.arguments[1]) && ($0["kCGWindowLayer"] as? Int) == 0 })
        """,
            str(process.pid),
        )
        # Check the actual UI choice without relying on window titles.
        libraries = os.pread(trace.fileno(), os.fstat(trace.fileno()).st_size, 0)
        if (
            b"libepsilon_desktop.dylib" in libraries
            or b"SwiftUI.framework" not in libraries
        ):
            raise RuntimeError("Expected native SwiftUI at startup")
        before = saved()
        if not 0 < before["whiteSeconds"] < initial["whiteSeconds"]:
            raise RuntimeError("The owner did not resume White's clock")
        run(HOST, expected=75)
        after = saved()
        if (
            process.poll() is not None
            or after["whiteSeconds"] > before["whiteSeconds"]
            or after["blackSeconds"] != initial["blackSeconds"]
            or after["timeControlIncrement"] != 2
        ):
            raise RuntimeError("Contender disrupted the current game")
    finally:
        # Simulate a crash. A stale file must not block the next client.
        if process.poll() is None:
            process.kill()
        process.wait(timeout=10)
        trace.close()


if __name__ == "__main__":
    if (
        os.getenv("CHECK_RUNNER") != "github-hosted"
        or os.getenv("RUNNER_OS") != "macOS"
    ):
        raise SystemExit("Requires a disposable hosted Mac")
    with tempfile.TemporaryDirectory(prefix="Relocated chess ") as relocated:
        run("ditto", "-x", "-k", BUILD / "EpsilonChess.zip", relocated)
        HOST = Path(relocated) / "Epsilon Chess.app/Contents/MacOS/EpsilonChess"
        game = dict(
            version=2,
            moves=["e2e4", "e7e5"],
            humanColor=0,
            isLocalTwoPlayer=True,
            timeControlMinutes=5,
            timeControlIncrement=2,
            whiteSeconds=300,
            blackSeconds=297,
        )
        run(
            "defaults",
            "write",
            DOMAIN,
            "savedCurrentGame",
            "-data",
            json.dumps(game).encode().hex(),
        )
        # Upgrade from a previous preference, then recover with ordinary defaults.
        run("defaults", "write", DOMAIN, "desktopInterface", "-string", "rune")
        check_owner()
        run("defaults", "delete", DOMAIN, "desktopInterface")
        check_owner()
        saved()
