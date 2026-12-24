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

[[ -x "$ENGINE" ]] || {
  echo "Engine is not executable: $ENGINE" >&2; exit 2
}
[[ -x "$STOCKFISH" ]] || {
  echo "Stockfish is not executable: $STOCKFISH" >&2; exit 2
}
command -v "$FASTCHESS" >/dev/null 2>&1 || {
  echo "fastchess not found: $FASTCHESS" >&2; exit 2
}
if ! [[ "$GAMES" =~ ^[0-9]+$ ]] || ! ((GAMES >= 2 && GAMES % 2 == 0)); then
  echo "GAMES must be a positive even integer" >&2
  exit 2
fi
if ! [[ "$CONCURRENCY" =~ ^[0-9]+$ ]] || ! ((CONCURRENCY >= 1)); then
  echo "CONCURRENCY must be a positive integer" >&2
  exit 2
fi
if ! [[ "$HASH" =~ ^[0-9]+$ ]] || ! ((HASH >= 1)); then
  echo "HASH must be a positive integer" >&2
  exit 2
fi
mkdir -p "$OUT"
ROUNDS=$((GAMES / 2))
FASTCHESS_VERSION="$("$FASTCHESS" --version 2>&1 | head -n 1 || true)"
STOCKFISH_VERSION="$("$STOCKFISH" --version 2>&1 | head -n 1 || true)"

python3 - "$ENGINE" "$STOCKFISH" "$FASTCHESS_VERSION" "$STOCKFISH_VERSION" "$LEVELS" "$GAMES" "$TC" "$CONCURRENCY" "$HASH" "$(command -v "$FASTCHESS")" "$OUT" <<'PY'
import json, os, platform, subprocess, sys
engine, stockfish, fastchess, sf_version, levels, games, tc, concurrency, hash_mb, fast_path, out = sys.argv[1:]
def sha(path):
    return subprocess.check_output(["sha256sum", path], text=True).split()[0]
sys.path.insert(0, "scripts")
from check_elo_anchors import validate
data = {
    "uci_elo": validate(stockfish, levels),
    "threads_per_engine": 1,
    "epsilon_own_book": False,
    "tablebases": "none configured",
    "openings_sha256": sha("scripts/openings.epd"),
    "opening_order": "sequential, reversed colors per round",
    "fastchess_sha256": sha(fast_path),
    "rustc": subprocess.check_output(["rustc", "-Vv"], text=True).strip(),
    "cpu": subprocess.check_output(["lscpu"], text=True),
    "platform": platform.platform(),
    "engine": "epsilon-chess",
    "engine_commit": subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip(),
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
    f.write("\n")
PY

read -ra anchors <<<"${LEVELS//$'\n'/ }"
for elo in "${anchors[@]}"; do
  [[ "$elo" =~ ^[0-9]+$ ]] || {
    echo "Invalid Stockfish UCI_Elo level: $elo" >&2; exit 2
  }
  echo "::group::Stockfish UCI_Elo $elo"
  "$FASTCHESS" \
    -engine cmd="$ENGINE" name=Epsilon option.Threads=1 option.Hash="$HASH" option.OwnBook=false \
    -engine cmd="$STOCKFISH" name="SF$elo" option.UCI_LimitStrength=true option.UCI_Elo="$elo" option.Threads=1 option.Hash="$HASH" \
    -each tc="$TC" \
    -openings file=scripts/openings.epd format=epd order=sequential \
    -rounds "$ROUNDS" -games 2 -repeat \
    -concurrency "$CONCURRENCY" -recover \
    -pgnout file="$OUT/sf$elo.pgn"
  echo "::endgroup::"
done
