"""Explicit, manual Developer ID staging only. Never publish or approve."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess

from mac_preflight import HELPER, accepted, inspect_bundle, require
from mac_universal import ARCHS, verify


def run(*args):
    return subprocess.check_output(args, text=True)


def stage(source, output, version, build, team, application, installer, profile):
    require(re.fullmatch(r"[A-Z0-9]{10}", team), "Expected Team ID")
    for identity, kind in [(application, "Application"), (installer, "Installer")]:
        require(
            identity.startswith(f"Developer ID {kind}: ")
            and identity.endswith(f" ({team})"),
            f"Expected Developer ID {kind} for specified team",
        )
    inspect_bundle(source, version, build, ARCHS, "direct")
    verify(source)
    output.mkdir(mode=0o700)
    app = output / "Epsilon Chess.app"
    run("ditto", source, app)
    for target in [app / "Contents" / HELPER, app]:
        run(
            "codesign",
            "--force",
            "--options",
            "runtime",
            "--timestamp",
            "--sign",
            application,
            target,
        )
        run("codesign", "--verify", "--strict", "--all-architectures", target)
    verify(app)
    package = output / f"EpsilonChess-v{version}-macOS-universal.pkg"
    run(
        "pkgbuild",
        "--component",
        app,
        "--install-location",
        "/Applications",
        "--sign",
        installer,
        "--timestamp",
        package,
    )
    result = json.loads(
        run(
            "xcrun",
            "notarytool",
            "submit",
            package,
            "--keychain-profile",
            profile,
            "--wait",
            "--output-format",
            "json",
        )
    )
    (output / "notary.json").write_text(json.dumps(result, indent=2))
    submission = result.get("id")
    accepted(result, submission)
    run("xcrun", "stapler", "staple", package)
    run("xcrun", "stapler", "validate", package)
    require(
        installer in run("pkgutil", "--check-signature", package),
        "Wrong package signer",
    )
    run("spctl", "--assess", "--type", "install", package)
    digest = hashlib.sha256(package.read_bytes()).hexdigest()
    metadata = dict(
        version=version,
        build=build,
        filename=package.name,
        sha256=digest,
        teamId=team,
        submissionId=submission,
        approved=False,
    )
    package.with_suffix(".pkg.json").write_text(json.dumps(metadata, indent=2) + "\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    for name in ("version", "build", "team", "application", "installer", "profile"):
        parser.add_argument("--" + name, required=True)
    parser.add_argument("--sign-and-submit", action="store_true", required=True)
    args = vars(parser.parse_args())
    args.pop("sign_and_submit")
    os.umask(0o077)
    stage(**args)
