"""Verify the shipped app after relocation, including two independent UCI players."""

import os
import plistlib
import signal
import subprocess
import sys
import tempfile
import zipfile
from contextlib import contextmanager
from pathlib import Path

from mac_universal import verify as verify_universal


@contextmanager
def player(binary, version):
    with subprocess.Popen(
        [binary], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1
    ) as process:

        def request(commands, prefix):
            print(commands, file=process.stdin, flush=True)
            lines = []
            for line in process.stdout:
                lines.append(line.strip())
                if lines[-1].startswith(prefix):
                    return lines
            raise RuntimeError(f"UCI exited before {prefix}: {lines}")

        try:
            hello = request("uci", "uciok")
            if f"id name Epsilon Chess {version}" not in hello or hello[-1] != "uciok":
                raise RuntimeError(f"Unexpected UCI identity: {hello}")
            if request("isready", "readyok")[-1] != "readyok":
                raise RuntimeError("Missing readyok")
            yield request
            print("quit", file=process.stdin, flush=True)
            if process.wait(timeout=5):
                raise RuntimeError("UCI quit failed")
        finally:
            if process.poll() is None:
                process.kill()


def timeout(*_):
    raise TimeoutError("Bundled UCI match timed out")


def check_native_archive(archive):
    with zipfile.ZipFile(archive) as package:
        for name in package.namelist():
            if "rune" in name.lower() or "epsilon_desktop" in name.lower():
                raise RuntimeError(f"Unexpected legacy desktop runtime in ZIP: {name}")


def verify(archive, version):
    check_native_archive(archive)
    with tempfile.TemporaryDirectory(prefix="Moved app ") as directory:
        subprocess.run(["ditto", "-x", "-k", archive, directory], check=True)
        app = Path(directory) / "Epsilon Chess.app"
        with (app / "Contents/Info.plist").open("rb") as info:
            manifest = plistlib.load(info)
        if (
            manifest["CFBundleIdentifier"] != "com.epsilonrecords.chess"
            or manifest["CFBundleExecutable"] != "EpsilonChess"
        ):
            raise RuntimeError("The shipping app identity changed")
        privacy = app / "Contents/Resources/PrivacyInfo.xcprivacy"
        source = Path(__file__).resolve().parents[1] / "Resources/PrivacyInfo.xcprivacy"
        if privacy.read_bytes() != source.read_bytes():
            raise RuntimeError(
                "The packaged privacy manifest differs from the release source"
            )
        host = app / "Contents/MacOS/EpsilonChess"
        if host.is_symlink() or not host.is_file() or not os.access(host, os.X_OK):
            raise RuntimeError("Missing executable app in ZIP")
        imports = subprocess.check_output(["otool", "-L", host], text=True).lower()
        if "swiftui.framework" not in imports or "epsilon_desktop" in imports:
            raise RuntimeError(
                "Expected a native SwiftUI host without the legacy desktop library"
            )
        binary = app / "Contents/MacOS/epsilon-engine"
        if (
            binary.is_symlink()
            or not binary.is_file()
            or not os.access(binary, os.X_OK)
        ):
            raise RuntimeError("Missing executable engine in ZIP")
        verify_universal(app)
        subprocess.run(["codesign", "--verify", "--strict", binary], check=True)
        subprocess.run(["codesign", "--verify", "--strict", "--deep", app], check=True)

        signal.signal(signal.SIGALRM, timeout)
        signal.alarm(30)
        with player(binary, version) as white, player(binary, version) as black:
            moves = []
            for engine, referee in [(white, black), (black, white)] * 4:
                position = "position startpos"
                if moves:
                    position += " moves " + " ".join(moves)
                divide = referee(position + "\nperft 2", "perft 2:")
                legal = {line.split(":")[0] for line in divide[:-1]}
                if not moves and len(legal) != 20:
                    raise RuntimeError(f"Unexpected opening moves: {divide}")
                move = engine(position + "\ngo depth 2", "bestmove ")[-1].split()[1]
                if move not in legal:
                    raise RuntimeError(f"Illegal move {move} after {moves}")
                moves.append(move)
            print("Bundled UCI smoke match:", *moves)
        signal.alarm(0)


if __name__ == "__main__":
    verify(*sys.argv[1:])
