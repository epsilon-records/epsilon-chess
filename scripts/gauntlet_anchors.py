"""Carry validated nominal settings between gauntlets without writing to git."""

import io
import json
import subprocess
import sys
import tempfile
from contextlib import redirect_stdout
from pathlib import Path

import check_elo_anchors
import elo_fit

DEFAULT = [2550, 2700, 2800, 2900, 3000]


def report(folder):
    files = sorted(folder.glob("*.pgn"))
    levels = elo_fit.main(files) if files else None
    if not levels:
        print("No anchor update. Keep the previous usable pool.")
        return
    print("\nNext automatic settings for this time control:", *levels)
    (folder / "next-anchors.json").write_text(json.dumps(levels) + "\n")


def previous(folder, sha, tc):
    meta = json.loads((folder / "metadata.json").read_text())
    if meta["engine_commit"] != sha or meta["time_control"] != tc:
        return None
    saved = folder / "next-anchors.json"
    if saved.exists():
        levels = json.loads(saved.read_text())
    elif (folder / "elo-summary.md").exists() and list(folder.glob("*.pgn")):
        # Bootstrap from a completed gauntlet predating automatic settings.
        with redirect_stdout(io.StringIO()):
            levels = elo_fit.main(sorted(folder.glob("*.pgn")))
    else:
        return None
    if (
        isinstance(levels, list)
        and len(levels) == 5
        and all(type(x) is int and 0 < x <= 10000 for x in levels)
        and levels == sorted(set(levels))
    ):
        return levels
    return None


def history(tc):
    runs = json.loads(
        subprocess.check_output(
            [
                "gh",
                "run",
                "list",
                "--workflow",
                "elo.yml",
                "--branch",
                "main",
                "--status",
                "success",
                "--limit",
                "10",
                "--json",
                "databaseId,event,headSha,headBranch",
            ],
            timeout=30,
        )
    )
    for run in runs:
        if run["headBranch"] != "main" or run["event"] not in (
            "schedule",
            "workflow_dispatch",
            "push",
        ):
            continue
        run_id = str(run["databaseId"])
        try:
            with tempfile.TemporaryDirectory() as tmp:
                subprocess.run(
                    [
                        "gh",
                        "run",
                        "download",
                        run_id,
                        "--name",
                        "epsilon-elo-gauntlet",
                        "--dir",
                        tmp,
                    ],
                    check=True,
                    timeout=45,
                    stdout=sys.stderr,
                )
                levels = previous(Path(tmp), run["headSha"], tc)
                if levels:
                    return levels, run_id
        except (
            OSError,
            ValueError,
            TypeError,
            KeyError,
            subprocess.SubprocessError,
        ) as error:
            print(f"Skipping gauntlet {run_id}: {error}", file=sys.stderr)
    return DEFAULT, "initial defaults"


def select(binary, override, tc):
    if override.strip():
        return check_elo_anchors.validate(binary, override)[
            "settings"
        ], "manual override"
    low, high = check_elo_anchors.bounds(binary)
    try:
        levels, source = history(tc)
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        print(f"Gauntlet history unavailable: {error}", file=sys.stderr)
        levels, source = DEFAULT, "initial defaults"
    if levels[0] < low or levels[-1] > high:
        levels = elo_fit.next_levels(levels[2], (levels[-1] - levels[0]) / 2, low, high)
    return levels, source


if __name__ == "__main__":
    if sys.argv[1] == "report":
        report(Path(sys.argv[2]))
    else:
        levels, source = select(*sys.argv[2:])
        print("Anchor source:", source, file=sys.stderr)
        print(*levels)
