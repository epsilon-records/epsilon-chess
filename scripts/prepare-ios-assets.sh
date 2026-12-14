#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p Resources/Assets.xcassets/AppIcon.appiconset
test -s Resources/AppIcon.png
# App Store icons must be opaque. Round-trip through JPEG to composite the existing
# transparent macOS icon artwork onto a solid background before writing the PNG asset.
TMP_BASE="$(mktemp -t epsilon-ios-icon)"
TMP_JPG="${TMP_BASE}.jpg"
rm -f "$TMP_BASE"
trap 'rm -f "$TMP_JPG"' EXIT
sips -s format jpeg Resources/AppIcon.png --out "$TMP_JPG" >/dev/null
sips -s format png "$TMP_JPG" --out Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png >/dev/null
