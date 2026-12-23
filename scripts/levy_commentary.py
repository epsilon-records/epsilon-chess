"""Preview the script or render one approved Fish Audio clip outside the app."""

import argparse
import http.client
import json
import os
import shutil
import subprocess
from pathlib import Path

REFERENCE = "56864186c8ee4e10920b4a102c27830b"
LINES = {
    "sacrifice-rook": "And there goes the rook! A rook sacrifice!",
    "sacrifice-queen": "Wait, the queen?! What a sacrifice!",
    "sacrifice-bishop": "A bishop sacrifice! Look at that!",
    "sacrifice-knight": "The knight goes flying in! What a sacrifice!",
    "sacrifice-pawn": "A pawn sacrifice!",
    "blunder": "Oh no! That's a blunder!",
    "mate": "Checkmate! What a finish!",
    "offer": "A sacrifice offer! Do you take it?",
    "missed-mate": "Oh, there was a forced mate!",
    "save": "What a save! That was nearly mate!",
    "swing": "And just like that, the tables turn!",
    "promotion": "All the way to promotion!",
    "en-passant": "En passant! You love to see it!",
    "tactic": "Look at that tactic!",
}


def render(name, folder):
    output = folder / f"levy-{name}.mp3"
    if output.exists():
        raise FileExistsError(output)
    if not shutil.which("ffprobe"):
        raise SystemExit("Install ffprobe before rendering.")
    key = os.environ.get("FISH_API_KEY")
    if not key:
        raise SystemExit("Set FISH_API_KEY in the rendering environment.")
    payload = json.dumps(dict(text=LINES[name], reference_id=REFERENCE, format="mp3"))
    conn = http.client.HTTPSConnection("api.fish.audio", timeout=60)
    try:
        conn.request(
            "POST",
            "/v1/tts",
            payload,
            {
                "Authorization": "Bearer " + key,
                "Content-Type": "application/json",
                "model": "s3-pro",
            },
        )
        response = conn.getresponse()
        if response.status != 200:
            raise RuntimeError(
                f"Fish Audio HTTP {response.status}. Check usage before retrying."
            )
        data = response.read(2_000_001)
    finally:
        conn.close()
    if not data or len(data) > 2_000_000:
        raise ValueError("Invalid response size")
    probe = subprocess.run(
        [
            "ffprobe",
            "-v",
            "error",
            "-f",
            "mp3",
            "-show_entries",
            "stream=codec_name",
            "-of",
            "csv=p=0",
            "pipe:0",
        ],
        input=data,
        capture_output=True,
        timeout=10,
    )
    if probe.returncode or probe.stdout.strip() != b"mp3":
        raise ValueError("Expected MP3 audio")
    with output.open("xb") as file:
        file.write(data)
    print(output)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--render", choices=LINES, help="One billable request in the current directory"
    )
    args = parser.parse_args()
    if args.render:
        render(args.render, Path.cwd())
    else:
        for name, line in LINES.items():
            print(name, line, sep="\t")


if __name__ == "__main__":
    main()
