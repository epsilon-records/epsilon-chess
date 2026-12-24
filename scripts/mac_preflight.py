"""Read-only checks for a locally staged Mac app. Never launch or sign it."""

import argparse
import json
import os
import plistlib
import re
import subprocess
from pathlib import Path

IDENTIFIER = "com.epsilonrecords.chess"
HOST = "EpsilonChess"
HELPER = "MacOS/epsilon-engine"


def require(ok, message):
    if not ok:
        raise ValueError(message)


def accepted(result, submission):
    require(
        isinstance(result, dict)
        and result.get("status") == "Accepted"
        and isinstance(submission, str)
        and submission.strip()
        and result.get("id") == submission,
        "Unconfirmed notarization",
    )


def inspect_bundle(app, version, build, architectures, channel):
    require(
        app.suffix == ".app" and app.is_dir() and not app.is_symlink(), "Expected .app"
    )
    contents = app / "Contents"
    code = ["MacOS/" + HOST]
    if HELPER:
        code.insert(0, HELPER)
    for path in app.rglob("*"):
        require(not path.is_symlink(), f"Review symlink {path}")
        if path.is_dir():
            require(
                path.suffix not in (".framework", ".app", ".xpc", ".appex", ".plugin"),
                f"Review nested bundle {path}",
            )
            continue
        require(path.is_file(), f"Unexpected special file {path}")
        if path not in [contents / name for name in code]:
            with path.open("rb") as stream:
                magic = stream.read(4).hex()
            require(
                not os.access(path, os.X_OK)
                and magic
                not in {
                    "feedface",
                    "cefaedfe",
                    "feedfacf",
                    "cffaedfe",
                    "cafebabe",
                    "bebafeca",
                    "cafebabf",
                    "bfbafeca",
                },
                f"Review extra code {path}",
            )

    info = plistlib.loads((contents / "Info.plist").read_bytes())
    require(
        re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version), "Expected numeric release"
    )
    require(
        re.fullmatch(r"[1-9][0-9]{0,3}(?:\.[0-9]{1,2}){0,2}", build), "Invalid build"
    )
    for key, expected in {
        "CFBundlePackageType": "APPL",
        "CFBundleIdentifier": IDENTIFIER,
        "CFBundleExecutable": HOST,
        "CFBundleShortVersionString": version,
        "CFBundleVersion": build,
    }.items():
        require(info.get(key) == expected, f"Check {key}")
    icon = info.get("CFBundleIconFile")
    require(
        isinstance(icon, str) and icon and Path(icon).name == icon, "Missing icon name"
    )
    resources = contents / "Resources"
    icon_data = (
        resources / (icon if icon.endswith(".icns") else icon + ".icns")
    ).read_bytes()
    require(
        icon_data.startswith(b"icns")
        and len(icon_data) > 8
        and int.from_bytes(icon_data[4:8], "big") == len(icon_data),
        "Invalid ICNS header",
    )
    if channel == "store":
        privacy = plistlib.loads((resources / "PrivacyInfo.xcprivacy").read_bytes())
        require(
            isinstance(privacy, dict)
            and type(privacy.get("NSPrivacyTracking")) is bool,
            "Review privacy manifest",
        )
    for name in code:
        binary = contents / name
        require(
            binary.is_file() and os.access(binary, os.X_OK),
            f"Missing executable {name}",
        )
        # Some Xcode versions treat a second architecture as another file.
        for arch in architectures:
            subprocess.run(["/usr/bin/lipo", binary, "-verify_arch", arch], check=True)
    return code


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--channel", choices=["direct", "store"], required=True)
    parser.add_argument("--version", required=True)
    parser.add_argument("--build", required=True)
    parser.add_argument(
        "--arch",
        action="append",
        choices=["arm64", "x86_64"],
        help="Compatibility option. Both architectures are always required.",
    )
    parser.add_argument("--notary-json", type=Path)
    parser.add_argument("--submission-id")
    args = parser.parse_args()
    if args.notary_json is not None or args.submission_id is not None:
        if (
            args.channel != "direct"
            or not args.notary_json
            or not (args.submission_id or "").strip()
        ):
            parser.error("Provide both notary options for direct distribution only")
        accepted(json.loads(args.notary_json.read_text()), args.submission_id)
    from mac_universal import ARCHS, verify

    verify(args.app)
    code = inspect_bundle(args.app, args.version, args.build, ARCHS, args.channel)
    print("Dry run only. Signing order:", *code[:-1], "then app" if HELPER else "app")
    print("Review signatures, resources and channel requirements separately.")


if __name__ == "__main__":
    main()
