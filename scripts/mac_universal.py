"""Check both Mac slices in the staged app without executing its contents."""
from pathlib import Path
import plistlib
import re
import subprocess
import sys

ARCHS = ("arm64", "x86_64")
REQUIRED = ['MacOS/EpsilonChess', 'MacOS/epsilon-engine']
MAGIC = {"feedface", "cefaedfe", "feedfacf", "cffaedfe",
         "cafebabe", "bebafeca", "cafebabf", "bfbafeca"}


def verify_binary(path):
    for arch in ARCHS:
        subprocess.run(["/usr/bin/lipo", path, "-verify_arch", arch], check=True)
        build = subprocess.check_output(
            ["xcrun", "vtool", "-arch", arch, "-show-build", path], text=True)
        match = re.search(r"^\s*minos\s+(\d+\.\d+(?:\.\d+)?)\s*$", build, re.M)
        # CI can reuse the standalone UCI binary. An older Intel deployment
        # target uses LC_VERSION_MIN_MACOSX instead of LC_BUILD_VERSION.
        if arch == "x86_64" and not match:
            commands = subprocess.check_output(
                ["otool", "-arch", arch, "-l", path], text=True)
            match = re.search(r"cmd LC_VERSION_MIN_MACOSX\s+cmdsize \d+\s+version (\d+\.\d+(?:\.\d+)?)\s", commands)
        elif not re.search(r"^\s*platform\s+MACOS\s*$", build, re.M):
            match = None
        if not match:
            raise ValueError(f"{path} {arch}: missing macOS build metadata")
        version = tuple(map(int, match[1].split(".")))
        if version > (14, 0, 0):
            raise ValueError(f"{path} {arch}: requires macOS {match[1]}")
        libs = subprocess.check_output(
            ["otool", "-arch", arch, "-L", path], text=True)
        for line in libs.splitlines()[1:]:
            if not line.strip().startswith(("/System/Library/", "/usr/lib/")):
                raise ValueError(f"{path} {arch}: review non-system dependency {line.strip()}")
        print(f"{path} {arch} macOS {match[1]}")


def verify(app):
    contents = app / "Contents"
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    if info.get("LSMinimumSystemVersion") != "14.0":
        raise ValueError("Expected macOS 14.0 minimum")
    found = set()
    for path in contents.rglob("*"):
        if path.is_symlink():
            raise ValueError(f"Unexpected symlink {path}")
        if path.is_file():
            with path.open("rb") as stream:
                if stream.read(4).hex() in MAGIC:
                    verify_binary(path)
                    found.add(str(path.relative_to(contents)))
    if found != set(REQUIRED):
        raise ValueError(f"Expected {REQUIRED}, found {sorted(found)}")


if __name__ == "__main__":
    verify(Path(sys.argv[1]))
