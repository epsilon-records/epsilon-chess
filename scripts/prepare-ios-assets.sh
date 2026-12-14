#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p Resources/Assets.xcassets/AppIcon.appiconset
test -s Resources/AppIcon.png
cp Resources/AppIcon.png Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png
