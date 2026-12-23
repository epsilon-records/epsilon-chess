"""Bind the two release archives to a successful, uncached main push.

The Actions API supplies archive digests and immutable IDs. Never extract paths
from the archive or execute a downloaded binary in the publisher.
"""

import hashlib
import io
import json
from pathlib import Path
import re
import shutil
import stat
import subprocess
import zipfile

WORKFLOW = ".github/workflows/build.yml"
PLATFORMS = ("linux", "macos")


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def files(platform, version):
    if platform == "linux":
        return {"epsilon-engine-linux-x86_64": Path("dist/epsilon-engine-linux-x86_64")}
    require(platform == "macos", "Unknown release platform")
    # The ad hoc app ZIP is a CI inspection artifact only.
    return {
        "epsilon-engine-macos-universal": Path("dist/epsilon-engine-macos-universal")
    }


def manifest(repo, sha, version, run_id, platform, hashes):
    return dict(
        repository=repo,
        workflow=WORKFLOW,
        event="push",
        ref="refs/heads/main",
        sha=sha,
        version=version,
        run_id=run_id,
        attempt=1,
        platform=platform,
        sha256=hashes,
    )


def stage(env, repo, version, platform, directory):
    sha = env["GITHUB_SHA"]
    require(
        env["GITHUB_REPOSITORY"] == repo
        and env["GITHUB_EVENT_NAME"] == "push"
        and env["GITHUB_REF"] == "refs/heads/main"
        and env["GITHUB_RUN_ATTEMPT"] == "1"
        and subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
        == sha,
        "Expected first main push at checked-out SHA",
    )
    directory.mkdir()
    hashes = {}
    for name, source in files(platform, version).items():
        require(
            source.is_file() and not source.is_symlink() and source.stat().st_size,
            "Invalid build output",
        )
        shutil.copyfile(source, directory / name)
        hashes[name] = hashlib.sha256((directory / name).read_bytes()).hexdigest()
    data = manifest(repo, sha, version, int(env["GITHUB_RUN_ID"]), platform, hashes)
    (directory / "manifest.json").write_text(json.dumps(data, sort_keys=True))


def select(api, repo, sha):
    workflow = api("actions/workflows/build.yml")
    require(
        workflow["path"] == WORKFLOW and workflow["state"] == "active",
        "Wrong or disabled build workflow",
    )
    workflow_id = int(workflow["id"])
    query = (
        f"actions/workflows/{workflow_id}/runs?event=push&branch=main&head_sha={sha}"
    )
    result = api(query)
    require(
        result["total_count"] == len(result["workflow_runs"]) == 1,
        "Expected exactly one build push for this SHA",
    )
    run = result["workflow_runs"][0]
    run_id = int(run["id"])
    repo_id = int(run["repository"]["id"])
    require(
        run_id > 0
        and repo_id > 0
        and run["workflow_id"] == workflow_id
        and run["path"] == WORKFLOW
        and run["event"] == "push"
        and run["repository"]["full_name"]
        == run["head_repository"]["full_name"]
        == repo
        and run["head_repository"]["id"] == repo_id
        and run["head_branch"] == "main"
        and run["head_sha"] == sha
        and run["run_attempt"] == 1
        and run["status"] == "completed"
        and run["conclusion"] == "success",
        "Build is not a successful first-attempt main push",
    )
    artifacts = api(f"actions/runs/{run_id}/artifacts?per_page=100")
    require(
        artifacts["total_count"] == len(artifacts["artifacts"]),
        "Incomplete artifact list",
    )
    pins = {}
    for platform in PLATFORMS:
        matches = [
            a
            for a in artifacts["artifacts"]
            if a["name"] == f"release-{platform}-{sha}"
        ]
        require(len(matches) == 1, f"Missing or ambiguous {platform} archive")
        artifact = matches[0]
        source = artifact["workflow_run"]
        require(
            artifact["expired"] is False
            and artifact["size_in_bytes"] > 0
            and type(artifact["id"]) is int
            and artifact["id"] > 0
            and re.fullmatch(r"sha256:[a-f0-9]{64}", artifact["digest"] or "")
            and source["id"] == run_id
            and source["head_sha"] == sha
            and source["head_branch"] == "main"
            and source["repository_id"] == source["head_repository_id"] == repo_id,
            "Invalid or expired artifact provenance",
        )
        pins[platform] = dict(id=artifact["id"], digest=artifact["digest"])
    require(
        len({pin["id"] for pin in pins.values()}) == len(PLATFORMS),
        "Repeated artifact ID",
    )
    return dict(run_id=run_id, archives=pins)


def download(repo, artifact_id):
    return subprocess.check_output(
        ["gh", "api", f"repos/{repo}/actions/artifacts/{artifact_id}/zip"]
    )


def restore(api, repo, sha, version, pins, directory):
    require(select(api, repo, sha) == pins, "Build changed after activation")
    directory.mkdir()
    for platform in PLATFORMS:
        pin = pins["archives"][platform]
        data = download(repo, pin["id"])
        require(
            "sha256:" + hashlib.sha256(data).hexdigest() == pin["digest"],
            "Downloaded archive digest mismatch",
        )
        with zipfile.ZipFile(io.BytesIO(data)) as archive:
            names = list(files(platform, version))
            require(
                sorted(archive.namelist()) == sorted(names + ["manifest.json"]),
                "Unexpected, missing or duplicate archive entries",
            )
            for entry in archive.infolist():
                require(
                    stat.S_IFMT(entry.external_attr >> 16) in (0, stat.S_IFREG)
                    and entry.file_size > 0,
                    "Invalid archive entry",
                )
            hashes = {}
            for name in names:
                payload = archive.read(name)
                hashes[name] = hashlib.sha256(payload).hexdigest()
                (directory / name).write_bytes(payload)
            expected = manifest(repo, sha, version, pins["run_id"], platform, hashes)
            require(
                json.loads(archive.read("manifest.json")) == expected,
                "Build manifest or payload checksum mismatch",
            )
    require(select(api, repo, sha) == pins, "Build changed during download")
