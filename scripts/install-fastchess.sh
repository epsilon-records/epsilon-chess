#!/usr/bin/env bash
set -euo pipefail

# Pinned upstream release; verify the downloaded archive before extracting it.
VERSION="v1.8.3-alpha"
ARCHIVE="fastchess-linux-x86-64.tar"
SHA256="7ab4879eda78de88f210d87c04c65f9ea274d20e18d4f1745c6a3ddd8ef35d7e"
DEST="${1:-.tools/fastchess}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

URL="https://github.com/Disservin/fastchess/releases/download/${VERSION}/${ARCHIVE}"
curl --fail --location --silent --show-error "$URL" -o "$TMP/$ARCHIVE"
echo "$SHA256  $TMP/$ARCHIVE" | sha256sum --check --status || {
  echo "fastchess archive checksum mismatch" >&2
  exit 1
}
tar -xf "$TMP/$ARCHIVE" -C "$TMP"
SOURCE="$TMP/fastchess-linux-x86-64/fastchess"
test -x "$SOURCE" || {
  echo "fastchess binary missing from release archive" >&2; exit 1
}
mkdir -p "$(dirname "$DEST")"
install -m 0755 "$SOURCE" "$DEST"
printf '%s\n' "$DEST"
