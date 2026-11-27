#!/usr/bin/env bash
# Runs the Realtime Database benchmark suite end to end: starts a private Database emulator (9410,
# hub 9510, logging 9610, project demo-rtdb-bench), runs every driver through the counting proxy,
# writes tool/bench_rtdb/results/<date>/{numbers.json,RESULTS.md}, and stops the emulator again
# (also on failure).
#
# Usage: tool/bench_rtdb.sh [run.dart options]       see tool/bench_rtdb/README.md
#   tool/bench_rtdb.sh --drivers=rest,js --scenarios=snapshot_1k,write_set
#   tool/bench_rtdb.sh --quick                        skips the 100k scenarios
#   OURS_B_TREE=/path/to/checkout tool/bench_rtdb.sh --drivers=ours,ours_b
#                                                     adds driver ours_b, built from that checkout
# Environment: BENCH_PORT (default 9410), EMULATOR_DIR, FIREBASE_CLI (see start_emulator.sh),
# OURS_B_TREE (see build_ours_b.sh).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
B="$ROOT/tool/bench_rtdb"
PORT="${BENCH_PORT:-9410}"

cleanup() { "$B/stop_emulator.sh" "$PORT" || true; }
trap cleanup EXIT

if [ ! -d "$B/js/node_modules/firebase" ]; then
  # Exact versions from the committed lockfile; no package's install script runs.
  (cd "$B/js" && npm ci --ignore-scripts --no-audit --no-fund --silent)
fi
(cd "$B" && dart pub get >/dev/null)
(cd "$B/appsup" && dart pub get >/dev/null)
(cd "$B/ours" && dart pub get >/dev/null)
mkdir -p "$B/build"
if [ -n "${OURS_B_TREE:-}" ]; then
  BENCH_OURS_B="$("$B/build_ours_b.sh" "$OURS_B_TREE" | tail -n 1)"
  BENCH_OURS_B_COMMIT="$(git -C "$OURS_B_TREE" rev-parse --short HEAD)"
  if [ -n "$(git -C "$OURS_B_TREE" status --short -- firebase_database firebase_core)" ]; then
    BENCH_OURS_B_COMMIT="$BENCH_OURS_B_COMMIT (dirty)"
  fi
  export BENCH_OURS_B BENCH_OURS_B_COMMIT
fi
"$B/start_emulator.sh" "$PORT"
cd "$B"
dart run bin/run.dart --emulator-port="$PORT" "$@"
