"""Verify the shipped app after relocation, including two independent UCI players."""
from contextlib import contextmanager
import os
import plistlib
from pathlib import Path
import signal
import subprocess
import sys
import tempfile


@contextmanager
def player(binary, version):
    with subprocess.Popen([binary], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          text=True, bufsize=1) as process:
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


def verify(archive, version):
    with tempfile.TemporaryDirectory(prefix="Moved app ") as directory:
        subprocess.run(["ditto", "-x", "-k", archive, directory], check=True)
        app = Path(directory) / "Epsilon Chess.app"
        with (app / "Contents/Info.plist").open("rb") as info:
            manifest = plistlib.load(info)
        if (manifest["CFBundleIdentifier"] != "com.epsilonrecords.chess"
                or manifest["CFBundleExecutable"] != "EpsilonChess"):
            raise RuntimeError("The shipping app identity changed")
        rune = app / "Contents/Frameworks/libepsilon_desktop.dylib"
        if rune.is_symlink() or not rune.is_file():
            raise RuntimeError("Missing Rune desktop library in ZIP")
        subprocess.run(["codesign", "--verify", "--strict", rune], check=True)
        host = app / "Contents/MacOS/EpsilonChess"
        for arch in subprocess.check_output(["lipo", "-archs", host], text=True).split():
            subprocess.run(["lipo", rune, "-verify_arch", arch], check=True)
        binary = app / "Contents/MacOS/epsilon-engine"
        if binary.is_symlink() or not binary.is_file() or not os.access(binary, os.X_OK):
            raise RuntimeError("Missing executable engine in ZIP")
        subprocess.run(["lipo", binary, "-verify_arch", "arm64", "x86_64"], check=True)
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
