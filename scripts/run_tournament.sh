#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 9 ]]; then
  echo "Usage: run_tournament.sh ENGINE STOCKFISH FASTCHESS LEVELS GAMES TC CONCURRENCY HASH OUTPUT_DIR" >&2
  exit 2
fi

ENGINE="$1"
STOCKFISH="$2"
FASTCHESS="$3"
LEVELS="$4"
GAMES="$5"
TC="$6"
CONCURRENCY="$7"
HASH="$8"
OUT="$9"

[[ -x "$ENGINE" ]] || { echo "Engine is not executable: $ENGINE" >&2; exit 2; }
[[ -x "$STOCKFISH" ]] || { echo "Stockfish is not executable: $STOCKFISH" >&2; exit 2; }
command -v "$FASTCHESS" >/dev/null 2>&1 || { echo "fastchess not found: $FASTCHESS" >&2; exit 2; }
[[ "$GAMES" =~ ^[0-9]+$ ]] && (( GAMES >= 2 && GAMES % 2 == 0 )) || { echo "GAMES must be a positive even integer" >&2; exit 2; }
[[ "$CONCURRENCY" =~ ^[0-9]+$ ]] && (( CONCURRENCY >= 1 )) || { echo "CONCURRENCY must be a positive integer" >&2; exit 2; }
[[ "$HASH" =~ ^[0-9]+$ ]] && (( HASH >= 1 )) || { echo "HASH must be a positive integer" >&2; exit 2; }
mkdir -p "$OUT"
ROUNDS=$((GAMES / 2))
FASTCHESS_VERSION="$("$FASTCHESS" --version 2>&1 | head -n 1 || true)"
STOCKFISH_VERSION="$("$STOCKFISH" --version 2>&1 | head -n 1 || true)"

for elo in $LEVELS; do
  [[ "$elo" =~ ^[0-9]+$ ]] || { echo "Invalid Stockfish UCI_Elo level: $elo" >&2; exit 2; }
  echo "::group::Stockfish UCI_Elo $elo"
  "$FASTCHESS" \
    -engine cmd="$ENGINE" name=Epsilon \
    -engine cmd="$STOCKFISH" name="SF$elo" option.UCI_LimitStrength=true option.UCI_Elo="$elo" option.Threads=1 option.Hash="$HASH" \
    -each tc="$TC" \
    -openings file=scripts/openings.epd format=epd order=random \
    -rounds "$ROUNDS" -games 2 -repeat \
    -concurrency "$CONCURRENCY" -recover \
    -pgnout file="$OUT/sf$elo.pgn"
  echo "::endgroup::"
done

python3 - "$ENGINE" "$STOCKFISH" "$FASTCHESS_VERSION" "$STOCKFISH_VERSION" "$LEVELS" "$GAMES" "$TC" "$CONCURRENCY" "$HASH" "$OUT" <<'PY'
import json, os, platform, subprocess, sys
engine, stockfish, fastchess, sf_version, levels, games, tc, concurrency, hash_mb, out = sys.argv[1:]
def sha(path):
    return subprocess.check_output(["sha256sum", path], text=True).split()[0]
data = {
    "engine": "epsilon-chess",
    "engine_commit": os.environ.get("GITHUB_SHA"),
    "engine_binary_sha256": sha(engine),
    "opponent": "Stockfish",
    "opponent_binary_sha256": sha(stockfish),
    "opponent_version": sf_version,
    "fastchess_version": fastchess,
    "levels": levels.split(),
    "games_per_level": int(games),
    "time_control": tc,
    "concurrency": int(concurrency),
    "hash_mb": int(hash_mb),
    "architecture": platform.machine(),
    "runner": os.environ.get("RUNNER_NAME"),
}
with open(os.path.join(out, "metadata.json"), "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
    f.write("\\n")
PY
