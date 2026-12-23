"""One serial, resumable line of experimental self-play candidates."""

import hashlib
import io
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import zipfile

WORKFLOW = ".github/workflows/policy-selfplay.yml"
GAMES, SIMULATIONS = 20, 32
BIN = Path("neural/target/release")


def require(ok, message):
    if not ok:
        raise ValueError(message)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def api(endpoint):
    return subprocess.check_output(
        ["gh", "api", "repos/" + os.environ["GITHUB_REPOSITORY"] + endpoint]
    )


def restore(repo, current, directory, fetch=api):
    def get(endpoint):
        return json.loads(fetch(endpoint))

    runs = get(
        "/actions/workflows/policy-selfplay.yml/runs?"
        "branch=main&event=schedule&status=success&per_page=1"
    )
    if runs["total_count"] == 0:
        require(not runs["workflow_runs"], "inconsistent run history")
        # Never silently restart when old runs have aged out or been deleted.
        require(
            os.environ["GITHUB_RUN_NUMBER"] == "1",
            "no previous success; review history",
        )
        directory.mkdir()
        (directory / "state.json").write_text(
            json.dumps(dict(run=None, total=0, seed=286368, sha256=None))
        )
        return
    (run,) = runs["workflow_runs"]
    parent = run["id"]
    require(
        parent < current
        and run["repository"]["full_name"] == repo
        and run["head_repository"]["full_name"] == repo
        and run["path"] == WORKFLOW
        and run["head_branch"] == "main"
        and run["event"] == "schedule"
        and run["run_attempt"] == 1
        and run["conclusion"] == "success",
        "unexpected training run",
    )
    listing = get(f"/actions/runs/{parent}/artifacts?name=policy-candidate")
    require(listing["total_count"] == 1, "missing or ambiguous parent artifact")
    (artifact,) = listing["artifacts"]
    require(
        artifact["name"] == "policy-candidate"
        and not artifact["expired"]
        and artifact["workflow_run"]["id"] == parent
        and artifact["workflow_run"]["head_sha"] == run["head_sha"]
        and 0 < artifact["size_in_bytes"] < 1000000,
        "invalid parent artifact",
    )
    archive = fetch(f"/actions/artifacts/{artifact['id']}/zip")
    require(
        "sha256:" + digest(archive) == artifact["digest"], "archive digest mismatch"
    )
    with zipfile.ZipFile(io.BytesIO(archive)) as z:
        require(
            sorted(z.namelist()) == ["policy.bin", "state.json"]
            and all(i.file_size < 500000 for i in z.infolist()),
            "unexpected files",
        )
        weights = z.read("policy.bin")
        state = json.loads(z.read("state.json"))
    require(
        state["run"] == parent
        and state["commit"] == run["head_sha"]
        and state["sha256"] == digest(weights)
        and 0 <= state["seed"] < 2**64
        and state["total"] > 0,
        "bad checkpoint state",
    )
    directory.mkdir()
    (directory / "policy.bin").write_bytes(weights)
    (directory / "state.json").write_text(json.dumps(state))


def train(current, commit, source, output):
    prev = json.loads((source / "state.json").read_text())
    output.mkdir()
    model = output / "policy.bin"
    cmd = [BIN / "selfplay", model, str(prev["seed"]), str(GAMES), str(SIMULATIONS)]
    if prev["run"] is not None:
        cmd.append(source / "policy.bin")
    log = subprocess.check_output(cmd, text=True)
    print(log)
    summary = re.search(r"trained on (\d+)/(\d+) games, next seed (\d+)\s*\Z", log)
    require(summary, "missing trainer summary")
    finished, attempted, seed = map(int, summary.groups())
    require(0 < finished <= attempted == GAMES, "no completed games")
    commands = (
        f"setoption name PolicyFile value {model}\n"
        "setoption name EpsilonEvaluator value PolicyValue\nposition startpos\ngo nodes 128\n"
    )
    result = subprocess.check_output(
        [BIN / "epsilon-neural"], input=commands, text=True
    )
    require(
        "info string EpsilonEvaluator PolicyValue\n" in result
        and "info nodes 128 " in result
        and re.search(r"^bestmove (?:([a-h])2\1[34]|b1[ac]3|g1[fh]3)$", result, re.M),
        "candidate failed UCI verification",
    )
    state = dict(
        run=current,
        commit=commit,
        parent=prev["run"],
        parent_sha256=prev["sha256"],
        start_seed=prev["seed"],
        seed=seed,
        completed=finished,
        attempted=attempted,
        simulations=SIMULATIONS,
        total=prev["total"] + finished,
        sha256=digest(model.read_bytes()),
    )
    (output / "state.json").write_text(json.dumps(state, indent=2) + "\n")
    print(json.dumps(state))


if __name__ == "__main__":
    run_id = int(os.environ["GITHUB_RUN_ID"])
    if sys.argv[1:] == ["restore"]:
        restore(os.environ["GITHUB_REPOSITORY"], run_id, Path("previous"))
    elif sys.argv[1:] == ["train"]:
        train(run_id, os.environ["GITHUB_SHA"], Path("previous"), Path("candidate"))
    else:
        sys.exit("expected restore or train")
