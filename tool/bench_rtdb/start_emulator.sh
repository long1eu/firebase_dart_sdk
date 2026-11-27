#!/usr/bin/env bash
# Starts a private Realtime Database emulator (firebase-tools, Java) in the background on 127.0.0.1:<port>,
# project demo-rtdb-bench, open rules plus .indexOn for the benchmark lists (tool/bench_rtdb/rules.json).
# No login, no real project: a demo- project id keeps the CLI offline.
#
# Usage: tool/bench_rtdb/start_emulator.sh [port]     (default 9410; hub 9510, logging 9610)
# Environment: EMULATOR_DIR (pid file, log, config; default tool/bench_rtdb/.emulator), FIREBASE_CLI,
#              RTDB_HUB_PORT, RTDB_LOGGING_PORT.
# The database emulator jar must already be in ~/.cache/firebase/emulators (firebase setup:emulators:database).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
EMU="${EMULATOR_DIR:-$HERE/.emulator}"
PORT="${1:-9410}"
HUB_PORT="${RTDB_HUB_PORT:-$((PORT + 100))}"
LOGGING_PORT="${RTDB_LOGGING_PORT:-$((PORT + 200))}"
PROJECT=demo-rtdb-bench
for P in "$PORT" "$HUB_PORT" "$LOGGING_PORT"; do
  case "$P" in
  '' | *[!0-9]*) echo "ports are numbers: $P"; exit 2 ;;
  9000 | 9100 | 9200 | 9300 | 8080 | 9099 | 4400 | 4500) echo "$P is a shared or default port"; exit 2 ;;
  esac
done
PID="$EMU/rtdb_emulator_$PORT.pid"
LOG="$EMU/rtdb_emulator_$PORT.log"
CFG="$EMU/rtdb_emulator_$PORT"
if [ -f "$PID" ] && kill -0 "$(cat "$PID")" 2>/dev/null; then
  echo "RTDB emulator already running on $PORT (pid $(cat "$PID"))"; exit 0
fi
for P in "$PORT" "$HUB_PORT" "$LOGGING_PORT"; do
  if curl -s -o /dev/null "http://127.0.0.1:$P"; then echo "Port $P is in use; not starting."; exit 1; fi
done
CLI="${FIREBASE_CLI:-}"
if [ -z "$CLI" ]; then
  # /usr/local/bin/firebase on this machine is an x86_64 binary that does not run; prefer a local npm install.
  MAIN="$(cd "$HERE" && git rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
  MAIN="${MAIN%/.git}"
  for C in "$EMU/node_modules/.bin/firebase" ${MAIN:+"$MAIN/.emulator/node_modules/.bin/firebase"}; do
    if [ -x "$C" ] && "$C" --version >/dev/null 2>&1; then CLI="$C"; break; fi
  done
  [ -n "$CLI" ] || CLI="$(command -v firebase || true)"
fi
{ [ -n "$CLI" ] && "$CLI" --version >/dev/null 2>&1; } || { echo "No working firebase CLI; set FIREBASE_CLI."; exit 1; }
ls "$HOME"/.cache/firebase/emulators/firebase-database-emulator-v*.jar >/dev/null 2>&1 || {
  echo "Database emulator jar missing; run: $CLI setup:emulators:database"; exit 1; }
command -v java >/dev/null || { echo "java not found"; exit 1; }
mkdir -p "$EMU" "$CFG" "$EMU/tmp_$PORT"
echo "$CLI" >"$EMU/firebase_cli_path"
cat >"$CFG/firebase.json" <<JSON
{
  "database": {"rules": "$HERE/rules.json"},
  "emulators": {
    "database": {"host": "127.0.0.1", "port": $PORT},
    "hub": {"host": "127.0.0.1", "port": $HUB_PORT},
    "logging": {"host": "127.0.0.1", "port": $LOGGING_PORT},
    "ui": {"enabled": false}
  }
}
JSON
(cd "$CFG" && exec env TMPDIR="$EMU/tmp_$PORT" nohup "$CLI" emulators:start --only database \
  --project "$PROJECT" --config "$CFG/firebase.json" >"$LOG" 2>&1) &
echo $! >"$PID"
for _ in $(seq 1 60); do
  curl -s -o /dev/null "http://127.0.0.1:$PORT" && break
  kill -0 "$(cat "$PID")" 2>/dev/null || { echo "Emulator died, see $LOG"; tail -20 "$LOG"; rm -f "$PID"; exit 1; }
  sleep 1
done
curl -s -o /dev/null "http://127.0.0.1:$PORT" || { echo "Timed out, see $LOG"; exit 1; }
echo "RTDB emulator up on 127.0.0.1:$PORT, hub $HUB_PORT, logging $LOGGING_PORT (pid $(cat "$PID"), log $LOG)"
