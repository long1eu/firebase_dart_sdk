#!/usr/bin/env bash
# Runs the whole test tree of cloud_functions_dart in headless Chrome, compiled with the compiler in the
# first argument, against a private Functions emulator on 127.0.0.1:9501 (or the port in FUNCTIONS_PORT).
# Files marked @TestOn('vm') are skipped by the runner; test/browser holds the tests that call the emulator.
#
# Usage: tool/test_browser_functions.sh <dart2js|dart2wasm>
#
# The script writes the port to cloud_functions/cloud_functions_dart/test/browser/emulator_port.txt
# (git-ignored; a browser test cannot read the environment) and removes it at the end, also after a failure.
# It starts the emulator with tool/start_functions_emulator.sh when nothing answers on the port, and in that
# case stops it again at the end. That script needs Node 22, firebase-tools and the fixture's packages
# (npm ci --prefix tool/functions_emulator/functions).
#
# Environment:
#   FUNCTIONS_PORT  the port of the emulator (default 9501; its hub and logging server take the next two ports)
#
# Exits non-zero if the run fails.
set -euo pipefail

if [ $# -ne 1 ]; then
  echo "usage: $0 <dart2js|dart2wasm>" >&2
  exit 2
fi
COMPILER="$1"
case "$COMPILER" in
dart2js | dart2wasm) ;;
*)
  echo "the compiler must be dart2js or dart2wasm" >&2
  exit 2
  ;;
esac

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PKG="$ROOT/cloud_functions/cloud_functions_dart"
PORT="${FUNCTIONS_PORT:-9501}"
case "$PORT" in
'' | *[!0-9]*)
  echo "FUNCTIONS_PORT must be a port number" >&2
  exit 2
  ;;
esac

PORT_FILE="$PKG/test/browser/emulator_port.txt"
STARTED=0
# shellcheck disable=SC2329 # invoked through the EXIT trap
cleanup() {
  rm -f "$PORT_FILE"
  if [ "$STARTED" = 1 ]; then
    "$ROOT/tool/stop_functions_emulator.sh" "$PORT"
  fi
}
trap cleanup EXIT

echo "$PORT" >"$PORT_FILE"

if ! curl -s -o /dev/null "http://127.0.0.1:$PORT"; then
  "$ROOT/tool/start_functions_emulator.sh" "$PORT"
  STARTED=1
fi

cd "$PKG"
dart pub get
echo "=== cloud_functions_dart: dart test -p chrome -c $COMPILER -j 1"
dart test --reporter expanded -p chrome -c "$COMPILER" -j 1
