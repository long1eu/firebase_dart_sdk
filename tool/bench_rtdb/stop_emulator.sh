#!/usr/bin/env bash
# Stops the RTDB emulator that start_emulator.sh started on this port (and its children), nothing else.
# Usage: tool/bench_rtdb/stop_emulator.sh [port]   (default 9410)
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
EMU="${EMULATOR_DIR:-$HERE/.emulator}"
PORT="${1:-9410}"
PIDFILE="$EMU/rtdb_emulator_$PORT.pid"
[ -f "$PIDFILE" ] || { echo "No pid file $PIDFILE"; exit 0; }
P="$(cat "$PIDFILE")"
kill -0 "$P" 2>/dev/null || { echo "not running"; rm -f "$PIDFILE"; exit 0; }
case "$(ps -p "$P" -o command= 2>/dev/null)" in
*emulators:start*rtdb_emulator_"$PORT"*) ;;
*) echo "pid $P is not this emulator; not stopping"; rm -f "$PIDFILE"; exit 1 ;;
esac
CHILDREN="$(pgrep -P "$P" || true)"
kill -INT "$P" 2>/dev/null || true
for _ in $(seq 1 30); do kill -0 "$P" 2>/dev/null || break; sleep 1; done
if kill -0 "$P" 2>/dev/null; then kill -KILL "$P" 2>/dev/null || true; fi
for C in $CHILDREN; do if kill -0 "$C" 2>/dev/null; then kill -TERM "$C" 2>/dev/null || true; fi; done
rm -f "$PIDFILE"
echo "RTDB emulator on $PORT stopped"
