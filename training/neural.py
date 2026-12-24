"""Run one Epsilon pilot and record reproducibility metadata. Standard library only."""

import argparse
import hashlib
import json
import os
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ENGINE = ROOT / "neural"


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("directory", type=Path)
    parser.add_argument("--seed", type=int, default=286368)
    parser.add_argument("--attempts", type=int, default=20)
    args = parser.parse_args()
    out = args.directory.resolve()
    out.mkdir(parents=True, exist_ok=False)
    result = subprocess.check_output(
        [
            "cargo",
            "run",
            "--locked",
            "-j1",
            "--bin",
            "epsilon-train",
            "--",
            str(out),
            str(args.seed),
            str(args.attempts),
        ],
        cwd=ENGINE,
        env=os.environ
        | {"CARGO_PROFILE_DEV_OPT_LEVEL": "2", "CARGO_PROFILE_DEV_DEBUG": "0"},
    )
    manifest = json.loads(result)
    manifest["rustc"] = subprocess.check_output(["rustc", "-V"], text=True).strip()
    manifest["revision"] = subprocess.check_output(
        ["git", "rev-parse", "HEAD"], cwd=ROOT, text=True
    ).strip()
    manifest["sha256"] = {name: sha(out / name) for name in ("model.bin", "games.tsv")}
    report = json.dumps(manifest, indent=2) + "\n"
    (out / "manifest.json").write_text(report)
    print(report)


if __name__ == "__main__":
    main()
