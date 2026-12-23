#!/usr/bin/env python3
"""Run reproducible, paired-color UCI engine matches with Cute Chess CLI."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
from datetime import datetime, timezone


def executable(value: str) -> str:
    path = shutil.which(value) if os.sep not in value else value
    if not path or not Path(path).is_file() or not os.access(path, os.X_OK):
        raise argparse.ArgumentTypeError(f"Not an executable: {value}")
    return str(Path(path).resolve())


def positive(value: str) -> int:
    number = int(value)
    if number < 1:
        raise argparse.ArgumentTypeError("Must be positive")
    return number


def sha256(path: str) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def command(args, pgn: Path):
    # Cute Chess alternates colors when -games 2 is paired with -repeat.
    # -rounds counts two-game encounters; -games 2 keeps the pairing explicit.
    return [
        args.cutechess,
        "-engine",
        f"name=Epsilon",
        f"cmd={args.engine}",
        "proto=uci",
        "option.OwnBook=false",
        "-engine",
        f"name=Opponent",
        f"cmd={args.opponent}",
        "proto=uci",
        "-each",
        f"tc={args.time_control}",
        f"option.Threads={args.threads}",
        f"option.Hash={args.hash}",
        "-rounds",
        str(args.pairs),
        "-games",
        "2",
        "-repeat",
        "-concurrency",
        str(args.concurrency),
        "-recover",
        "-pgnout",
        str(pgn),
        "-ratinginterval",
        "1",
    ]


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--engine", required=True, type=executable)
    parser.add_argument("--opponent", required=True, type=executable)
    parser.add_argument("--cutechess", default="cutechess-cli", type=executable)
    parser.add_argument(
        "--pairs",
        type=positive,
        default=10,
        help="Two games per pair, alternating colors",
    )
    parser.add_argument(
        "--time-control", default="40/60+0.5", help="Cute Chess tc syntax"
    )
    parser.add_argument("--threads", type=positive, default=1)
    parser.add_argument("--hash", type=positive, default=64)
    parser.add_argument("--concurrency", type=positive, default=1)
    parser.add_argument("--output", type=Path, default=Path("match-results"))
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args(argv)
    if not args.time_control or args.time_control.startswith("-"):
        parser.error("Invalid time control")
    args.output.mkdir(parents=True, exist_ok=True)
    pgn = args.output / "games.pgn"
    cmd = command(args, pgn)
    metadata = {
        "created_utc": datetime.now(timezone.utc).isoformat(),
        "engine": {"path": args.engine, "sha256": sha256(args.engine)},
        "opponent": {"path": args.opponent, "sha256": sha256(args.opponent)},
        "cutechess": args.cutechess,
        "pairs": args.pairs,
        "games": args.pairs * 2,
        "time_control": args.time_control,
        "threads": args.threads,
        "hash_mb": args.hash,
        "concurrency": args.concurrency,
        "command": cmd,
    }
    (args.output / "metadata.json").write_text(json.dumps(metadata, indent=2) + "\n")
    if args.dry_run:
        print(json.dumps(metadata, indent=2))
        return 0
    with (args.output / "match.log").open("w") as log:
        process = subprocess.Popen(
            cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True
        )
        try:
            assert process.stdout is not None
            for line in process.stdout:
                sys.stdout.write(line)
                log.write(line)
                log.flush()
            code = process.wait()
        except KeyboardInterrupt:
            process.terminate()
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
            return 130
    metadata["exit_code"] = code
    metadata["pgn_exists"] = pgn.is_file()
    (args.output / "metadata.json").write_text(json.dumps(metadata, indent=2) + "\n")
    return code


if __name__ == "__main__":
    sys.exit(main())
