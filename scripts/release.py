"""Manual GitHub release. Any failure after reservation consumes the version."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tomllib

REPO = "epsilon-records/epsilon-chess"


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def version():
    with open("engine/Cargo.toml", "rb") as manifest:
        value = tomllib.load(manifest)["package"]["version"]
    require(re.fullmatch(r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}", value),
            "Expected a stable X.Y.Z engine version")
    return value


def api(path, *args):
    endpoint = path if path.startswith("https://") else f"repos/{REPO}/{path}"
    return json.loads(subprocess.check_output(["gh", "api", endpoint, *args]))


def check_main(sha):
    head = api("git/ref/heads/main")
    require(head["object"]["sha"] == sha, "main moved")


def check_unused(tag):
    # Historical tags also seen in local clones but absent from remote inventory.
    require(tag not in {"v1.1.1", *(f"v1.{i}.0" for i in range(13))},
            "Previously tagged version")
    for resource, field in (("tags", "name"), ("releases", "tag_name")):
        pages = api(f"{resource}?per_page=100", "--paginate", "--slurp")
        require(isinstance(pages, list) and pages, "Missing inventory")
        for page in pages:
            require(isinstance(page, list), "Invalid inventory")
            for item in page:
                name = item[field]
                require(name and name != tag and not name.startswith(tag + "+"),
                        f"Reserved or invalid tag: {name}")


def activate(env, value):
    sha = env["GITHUB_SHA"]
    require(env["GITHUB_REPOSITORY"] == REPO
            and env["GITHUB_EVENT_NAME"] == "workflow_dispatch"
            and env["GITHUB_REF"] == "refs/heads/main"
            and env["GITHUB_RUN_ATTEMPT"] == "1"
            and re.fullmatch("[0-9a-f]{40}", sha)
            and env["REQUESTED_SHA"] == sha
            and env["REQUESTED_VERSION"] == value, "Invalid release activation")
    check_main(sha)
    check_unused("v" + value)
    return sha


def release_body(tag, sha):
    notes = Path("docs/releases") / f"{tag}.md"
    source = f"Source commit: {sha}"
    if not notes.is_file():
        return source
    return f"{notes.read_text(encoding='utf-8').strip()}\n\n{source}"


def publish(env, directory):
    value = version()
    tag = "v" + value
    body = release_body(tag, env["GITHUB_SHA"])
    names = [f"EpsilonChess-{tag}-macOS.zip", "epsilon-engine-macos-universal",
             "epsilon-engine-linux-x86_64"]
    require(sorted(p.name for p in directory.iterdir()) == sorted(names), "Unexpected assets")
    assets = {}
    for name in names:
        path = directory / name
        require(path.is_file() and not path.is_symlink() and path.stat().st_size,
                "Empty or invalid asset")
        assets[name] = hashlib.sha256(path.read_bytes()).hexdigest()
    sums = directory / "SHA256SUMS.txt"
    sums.write_text("".join(f"{digest}  {name}\n" for name, digest in assets.items()))
    assets[sums.name] = hashlib.sha256(sums.read_bytes()).hexdigest()

    sha = activate(env, value)
    # Create-only reservation. Never resume an existing tag or draft.
    check_main(sha)
    ref = api("git/refs", "-f", f"ref=refs/tags/{tag}", "-f", f"sha={sha}")
    require(ref["object"]["sha"] == sha, "Reservation mismatch")
    draft = api("releases", "-f", f"tag_name={tag}", "-F", "draft=true",
                "-f", f"name=Epsilon Chess {value}", "-f", f"body={body}")
    require(draft["draft"] is True and draft["tag_name"] == tag, "Unexpected release")
    release = f"releases/{int(draft['id'])}"
    for name, digest in assets.items():
        uploaded = api(f"https://uploads.github.com/repos/{REPO}/{release}/assets?name={name}",
                       "--method", "POST", "-H", "Content-Type: application/octet-stream",
                       "--input", str(directory / name))
        require(uploaded["name"] == name and uploaded["state"] == "uploaded"
                and uploaded["digest"] == "sha256:" + digest, "Upload verification failed")

    current = api(release)
    require(current["draft"] is True and current["tag_name"] == tag
            and len(current["assets"]) == len(assets)
            and {a["name"]: a["digest"] for a in current["assets"]}
            == {name: "sha256:" + digest for name, digest in assets.items()},
            "Draft changed")
    require(api(f"git/ref/tags/{tag}")["object"]["sha"] == sha, "Tag changed")
    check_main(sha)
    api(release, "--method", "PATCH", "-F", "draft=false", "-f", "make_latest=true")


if __name__ == "__main__":
    if sys.argv[1:] == ["version"]:
        print("version=" + version())
    elif sys.argv[1:] == ["check"]:
        activate(os.environ, version())
    elif sys.argv[1:] == ["publish"]:
        publish(os.environ, Path("release-assets"))
    else:
        raise SystemExit("Expected version, check or publish")
